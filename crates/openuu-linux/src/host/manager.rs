//! Unified Linux Host Coordinator orchestrating `CoreBridge` incoming Host events,
//! `.desktop` & live window catalog (`ListAppsReq`), X11 / Wayland Portal / GNOME Wayland
//! full-screen & multi-window streaming, popup topology updates, remote resize, Snug
//! `MobileViewportCoordinator`, `HostAudioStreamer`, clipboard sync, and file drop reception.

use std::collections::{HashMap, HashSet};
use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread;
use std::time::{Duration, Instant};

use crate::bridge::{BridgeEvent, CoreBridge};
use crate::client::clipboard::sha256_hex;
use crate::host::desktop_catalog::{
    is_zoomable_app_identifier, process_comm_name, resolve_icon_png_b64, DesktopAppCatalog,
};
use crate::host::mobile_viewport::{MobileViewportCoordinator, MobileViewportSpec};
use crate::host::platform::{detect_host_environment, HostBackendKind, HostWindowSnapshot};
use crate::host::wayland_gnome::{GnomeWindowStreamHandle, WaylandGnomeBridge};
use crate::host::wayland_portal::{PortalInputCmd, WaylandPortalHandle};
use crate::host::x11_backend::X11HostBackend;
use crate::i18n::{is_chinese, tr};
use crate::media::audio_streamer::HostAudioStreamer;
use crate::media::video_encoder::{
    compute_stream_params, BgraVideoEncoder, EncodedFrameCallback, PipeWireVideoEncoder,
};
use crate::models::{
    ClientStreamQualityConfig, ControlEvent, LinuxPrefs, RelayBudget, RemoteAppSummary,
    RemoteAppWindowBrief, StreamNetworkTier, WindowTopologyItem, FULL_DESKTOP_BUNDLE_ID,
    FULL_DESKTOP_WINDOW_ID, LOCKED_ORIGINAL,
};
use crate::ui::main_window::HostUiController;

struct X11StreamSlot {
    encoder: BgraVideoEncoder,
    last_w: u32,
    last_h: u32,
    force_kf: bool,
}

struct HostActiveSession {
    is_full_desktop: bool,
    shared_app_ids: HashSet<String>,
    shared_pids: HashSet<u32>,
    target_window_ids: HashSet<u32>,
    last_topology: Vec<WindowTopologyItem>,
    last_snapshots: HashMap<u32, HostWindowSnapshot>,
    network_tier: StreamNetworkTier,
    is_physical_lan: bool,
    rtt_ms: u32,
    congestion_level: u32,
    last_congestion_at: Option<Instant>,
    last_backoff_at: Option<Instant>,
    pending_keyframes: HashSet<u32>,
    quality: ClientStreamQualityConfig,
    relay_budget: RelayBudget,
    wayland_portal: Option<WaylandPortalHandle>,
    wayland_portal_attempted: bool,
    wayland_fs_encoder: Option<Arc<PipeWireVideoEncoder>>,
    gnome_streams: HashMap<u32, Arc<GnomeWindowStreamHandle>>,
}

impl Default for HostActiveSession {
    fn default() -> Self {
        Self {
            is_full_desktop: false,
            shared_app_ids: HashSet::new(),
            shared_pids: HashSet::new(),
            target_window_ids: HashSet::new(),
            last_topology: Vec::new(),
            last_snapshots: HashMap::new(),
            network_tier: StreamNetworkTier::Lan,
            is_physical_lan: false,
            rtt_ms: 0,
            congestion_level: 0,
            last_congestion_at: None,
            last_backoff_at: None,
            pending_keyframes: HashSet::new(),
            quality: ClientStreamQualityConfig::default(),
            relay_budget: RelayBudget::default(),
            wayland_portal: None,
            wayland_portal_attempted: false,
            wayland_fs_encoder: None,
            gnome_streams: HashMap::new(),
        }
    }
}

impl HostActiveSession {
    fn clear_backoff(&mut self) {
        self.congestion_level = 0;
        self.last_congestion_at = None;
        self.last_backoff_at = None;
    }

    fn reset_network(&mut self) {
        self.relay_budget = RelayBudget::default();
        self.quality = ClientStreamQualityConfig::default();
        self.pending_keyframes.clear();
        self.clear_backoff();
        self.network_tier = StreamNetworkTier::Lan;
        self.is_physical_lan = false;
        self.rtt_ms = 0;
    }

    fn set_network_tier(&mut self, tier: StreamNetworkTier) {
        if self.network_tier != tier {
            self.network_tier = tier;
            self.relay_budget = RelayBudget::default();
            self.clear_backoff();
        }
    }

    fn set_relay_budget(&mut self, budget: RelayBudget) {
        // The same callback also reports constrained direct paths. Keep that
        // sample for a later switch into locked mode without changing other presets.
        if self.network_tier != StreamNetworkTier::Lan && self.relay_budget != budget {
            self.relay_budget = budget;
            if self.uses_transport_budget() {
                self.clear_backoff();
            }
        }
    }

    fn uses_transport_budget(&self) -> bool {
        self.network_tier == StreamNetworkTier::WanRelay
            || (self.network_tier == StreamNetworkTier::WanDirect
                && self.quality.mode == LOCKED_ORIGINAL)
    }

    fn effective_quality(&self) -> ClientStreamQualityConfig {
        if self.uses_transport_budget() {
            self.relay_budget.limit(self.quality)
        } else {
            self.quality
        }
    }

    fn clear_streams(&mut self) {
        self.is_full_desktop = false;
        self.is_physical_lan = false;
        self.shared_app_ids.clear();
        self.shared_pids.clear();
        self.target_window_ids.clear();
        self.pending_keyframes.clear();
        self.last_topology.clear();
        self.gnome_streams.clear();
        self.wayland_fs_encoder = None;
        self.wayland_portal_attempted = false;
    }

    fn has_active_streams(&self) -> bool {
        self.is_full_desktop
            || !self.shared_app_ids.is_empty()
            || !self.target_window_ids.is_empty()
    }

    fn record_congestion(&mut self, window_id: u32, now: Instant) {
        // Recovery is per window. The bitrate budget is shared across the session.
        self.pending_keyframes.insert(window_id);
        if self.uses_transport_budget() && self.relay_budget != RelayBudget::default() {
            return; // The transport already reduced the relay budget.
        }
        self.last_congestion_at = Some(now);
        if self
            .last_backoff_at
            .is_none_or(|last| now.saturating_duration_since(last) >= Duration::from_millis(1500))
        {
            self.congestion_level = (self.congestion_level + 1).min(3);
            self.last_backoff_at = Some(now);
        }
    }

    fn needs_keyframe(&self, window_id: u32) -> bool {
        self.pending_keyframes.contains(&0) || self.pending_keyframes.contains(&window_id)
    }
}

pub struct HostSessionCoordinator {
    bridge: Arc<CoreBridge>,
    catalog: Mutex<DesktopAppCatalog>,
    mobile_vp: MobileViewportCoordinator,
    audio_streamer: HostAudioStreamer,
    session: Arc<Mutex<HostActiveSession>>,
    x11_backend: Mutex<Option<Arc<X11HostBackend>>>,
    gnome_bridge: Mutex<Option<Arc<WaylandGnomeBridge>>>,
    bind_port_pref: u16,
    bound_port: AtomicU32,
    active_pin: Mutex<String>,
    running: AtomicBool,
    client_connected: AtomicBool,
    clipboard_sync_enabled: AtomicBool,
    last_clipboard_hash: Mutex<String>,
    target_fps: AtomicU32,
    dynamic_res: AtomicBool,
    closed: AtomicBool,
    capture_wake: (Mutex<bool>, Condvar),
}

impl HostSessionCoordinator {
    pub fn start_new(bridge: Arc<CoreBridge>, prefs: &LinuxPrefs) -> Arc<Self> {
        let br_audio = bridge.clone();
        let audio_streamer = HostAudioStreamer::new(Arc::new(
            move |codec, flags, ch, sr, ts, data| {
                let _ = br_audio.send_audio_frame(codec, flags, ch, sr, ts, data);
            },
        ));

        let x11_opt = if detect_host_environment().backend_kind == HostBackendKind::X11 {
            X11HostBackend::connect().ok().map(Arc::new)
        } else {
            None
        };
        let gnome_opt =
            if detect_host_environment().backend_kind == HostBackendKind::WaylandGnomeExtension {
                WaylandGnomeBridge::connect().ok().map(Arc::new)
            } else {
                None
            };

        let coord = Arc::new(Self {
            bridge: bridge.clone(),
            catalog: Mutex::new(DesktopAppCatalog::scan()),
            mobile_vp: MobileViewportCoordinator::new(),
            audio_streamer,
            session: Arc::new(Mutex::new(HostActiveSession::default())),
            x11_backend: Mutex::new(x11_opt),
            gnome_bridge: Mutex::new(gnome_opt),
            bind_port_pref: prefs.host_port,
            bound_port: AtomicU32::new(0),
            active_pin: Mutex::new(prefs.host_pin.clone()),
            running: AtomicBool::new(false),
            client_connected: AtomicBool::new(false),
            clipboard_sync_enabled: AtomicBool::new(prefs.clipboard_sync),
            last_clipboard_hash: Mutex::new(String::new()),
            target_fps: AtomicU32::new(prefs.target_fps.clamp(20, 60)),
            dynamic_res: AtomicBool::new(prefs.dynamic_resolution),
            closed: AtomicBool::new(false),
            capture_wake: (Mutex::new(false), Condvar::new()),
        });

        if prefs.host_enabled {
            let _ = coord.set_enabled(true);
        }

        let c_events = coord.clone();
        thread::Builder::new()
            .name("openuu-host-events".to_string())
            .spawn(move || c_events.event_loop())
            .expect("spawn host event loop");

        let c_capture = coord.clone();
        thread::Builder::new()
            .name("openuu-host-capture".to_string())
            .spawn(move || c_capture.x11_and_topology_worker_loop())
            .expect("spawn host capture loop");

        let c_clip = coord.clone();
        thread::Builder::new()
            .name("openuu-host-clipboard".to_string())
            .spawn(move || c_clip.clipboard_poll_loop())
            .expect("spawn host clipboard loop");

        coord
    }

    pub fn shutdown(&self) {
        self.closed.store(true, Ordering::Relaxed);
        self.notify_capture_wakeup();
        let _ = self.set_enabled(false);
    }

    fn notify_capture_wakeup(&self) {
        let (lock, cvar) = &self.capture_wake;
        if let Ok(mut woken) = lock.lock() {
            *woken = true;
            cvar.notify_one();
        }
    }

    fn wait_capture_budget(&self, timeout: Duration) {
        let (lock, cvar) = &self.capture_wake;
        if let Ok(mut woken) = lock.lock() {
            if !*woken {
                if let Ok((guard, _)) = cvar.wait_timeout(woken, timeout) {
                    woken = guard;
                } else {
                    return;
                }
            }
            *woken = false;
        }
    }

    fn ensure_x11(&self) -> Option<Arc<X11HostBackend>> {
        let mut g = self.x11_backend.lock().ok()?;
        if g.is_none() && std::env::var("DISPLAY").map(|s| !s.is_empty()).unwrap_or(false) {
            *g = X11HostBackend::connect().ok().map(Arc::new);
        }
        g.clone()
    }

    fn ensure_gnome(&self) -> Option<Arc<WaylandGnomeBridge>> {
        let mut g = self.gnome_bridge.lock().ok()?;
        if g.is_none() {
            *g = WaylandGnomeBridge::connect().ok().map(Arc::new);
        }
        g.clone()
    }

    fn sync_diag_state(&self) {
        let env = detect_host_environment();
        let active_cnt = self
            .session
            .lock()
            .map(|s| {
                if s.is_full_desktop {
                    1
                } else {
                    s.last_topology.len() as u32
                }
            })
            .unwrap_or(0);
        self.bridge.update_host_diag_state(
            active_cnt,
            self.target_fps.load(Ordering::Relaxed),
            self.dynamic_res.load(Ordering::Relaxed),
            env.has_screen_capture,
            env.has_input_injection,
        );
    }

    fn event_loop(self: Arc<Self>) {
        let rx = self.bridge.receiver();
        while !self.closed.load(Ordering::Relaxed) {
            let Ok(evt) = rx.recv_blocking() else {
                break;
            };
            match evt {
                BridgeEvent::Status(msg) => {
                    let lc = msg.to_ascii_lowercase();
                    if lc.starts_with("client connected:") {
                        self.client_connected.store(true, Ordering::Relaxed);
                        // Replacing an active peer need not emit a disconnect first.
                        if let Ok(mut sess) = self.session.lock() {
                            sess.reset_network();
                        }
                    } else if lc == "client disconnected" {
                        self.on_client_disconnected();
                    }
                }
                BridgeEvent::Control(ctrl) => self.handle_control_event(ctrl),
                _ => {}
            }
        }
    }

    fn on_client_disconnected(&self) {
        self.client_connected.store(false, Ordering::Relaxed);
        self.audio_streamer.set_active_scope(false);
        if let Ok(mut sess) = self.session.lock() {
            sess.clear_streams();
            sess.reset_network();
        }
        self.restore_mobile_windows();
        self.sync_diag_state();
    }

    fn handle_control_event(&self, ctrl: ControlEvent) {
        match ctrl {
            ControlEvent::ListAppsReq { include_installed } => {
                let apps = self.build_app_catalog_response(include_installed);
                let _ = self.bridge.send_app_list(&apps);
            }
            ControlEvent::StartSession {
                bundle_id,
                window_id,
            } => {
                self.handle_start_session(&bundle_id, window_id);
            }
            ControlEvent::StopSession { window_id } => {
                self.handle_stop_session(window_id);
            }
            ControlEvent::RequestKeyframe { window_id } => {
                if let Ok(mut sess) = self.session.lock() {
                    sess.pending_keyframes.insert(window_id);
                }
            }
            ControlEvent::ResizeWindow {
                window_id,
                width,
                height,
            } => {
                self.handle_resize_window(window_id, width, height);
            }
            ControlEvent::Mouse {
                window_id,
                x,
                y,
                event_type,
                button,
                ..
            } => {
                self.handle_mouse(window_id, x, y, event_type, button);
                self.notify_capture_wakeup();
            }
            ControlEvent::Scroll {
                window_id,
                x,
                y,
                delta_x,
                delta_y,
                ..
            } => {
                self.handle_scroll(window_id, x, y, delta_x, delta_y);
                self.notify_capture_wakeup();
            }
            ControlEvent::Key {
                window_id,
                key_code,
                is_down,
                modifiers,
                ..
            } => {
                self.handle_key(window_id, key_code, is_down, modifiers);
                self.notify_capture_wakeup();
            }
            ControlEvent::TextCommit { window_id, text } => {
                self.handle_text_commit(window_id, &text);
                self.notify_capture_wakeup();
            }
            ControlEvent::AudioControl {
                audio_enabled,
                mute_host,
            } => {
                self.audio_streamer
                    .update_preferences(audio_enabled, mute_host);
            }
            ControlEvent::StreamQuality {
                quality_mode,
                max_long_edge,
                max_fps,
                max_bitrate_kbps,
                prefer_hevc,
                hevc_unsupported,
            } => {
                if let Ok(mut sess) = self.session.lock() {
                    sess.quality = ClientStreamQualityConfig {
                        mode: quality_mode,
                        max_long_edge,
                        max_fps,
                        max_bitrate_kbps,
                        prefer_hevc,
                        hevc_unsupported,
                    };
                    if sess.uses_transport_budget() && sess.relay_budget != RelayBudget::default() {
                        sess.clear_backoff();
                    }
                }
            }
            ControlEvent::RelayBudget(budget) => {
                if let Ok(mut sess) = self.session.lock() {
                    sess.set_relay_budget(budget);
                }
            }
            ControlEvent::CongestionHint { window_id } => {
                if let Ok(mut sess) = self.session.lock() {
                    sess.record_congestion(window_id, Instant::now());
                }
            }
            ControlEvent::LinkQuality {
                link_mode,
                rtt_ms,
                physical_lan,
                ..
            } => {
                if let Ok(mut sess) = self.session.lock() {
                    sess.set_network_tier(StreamNetworkTier::from_link_mode(&link_mode));
                    sess.rtt_ms = rtt_ms;
                    sess.is_physical_lan = physical_lan;
                }
            }
            ControlEvent::HostScreenPowerReq { .. } => {
                // v0.10.5 Security Policy (#36): Linux desktop Host operates strictly on the
                // visible physical display (Mode A) and never blanks/turns off physical monitors
                // or isolates windows onto hidden displays over non-LAN connections.
                let phys_lan = self
                    .session
                    .lock()
                    .map(|s| s.is_physical_lan)
                    .unwrap_or(false);
                let hint = if phys_lan { "unsupported" } else { "lan_only" };
                let _ = self
                    .bridge
                    .send_host_screen_power_state(false, false, phys_lan, false, hint);
            }
            ControlEvent::MobileViewport {
                enabled,
                canvas_width_pt,
                canvas_height_pt,
                preferred_base_width,
                device_kind,
                target_window_id,
                font_zoom_delta,
                has_default_zoom_override,
                default_zoom_steps,
                height_overflow_policy,
                force_restore_all,
                ..
            } => {
                self.handle_mobile_viewport(MobileViewportSpec {
                    enabled,
                    canvas_width_pt,
                    canvas_height_pt,
                    preferred_base_width,
                    device_kind,
                    target_window_id,
                    font_zoom_delta,
                    has_default_zoom_override,
                    default_zoom_steps,
                    height_overflow_policy,
                    force_restore_all,
                });
            }
            ControlEvent::AppAction {
                action,
                bundle_id,
                pid,
                window_id,
            } => {
                self.handle_app_action(action, &bundle_id, pid, window_id);
            }
            ControlEvent::FileDrop { local_path, .. } => {
                self.handle_incoming_file_drop(&local_path);
            }
            ControlEvent::ClipboardSync {
                content_hash,
                clip_kind,
                text,
                ..
            } => {
                if self.clipboard_sync_enabled.load(Ordering::Relaxed)
                    && clip_kind == 0
                    && !text.is_empty()
                {
                    self.apply_remote_clipboard_text(&content_hash, &text);
                }
            }
            _ => {}
        }
    }

    fn build_app_catalog_response(&self, include_installed: bool) -> Vec<RemoteAppSummary> {
        let prefer_zh = is_chinese();
        let host_name = self.bridge.identity_snapshot().device_name;
        let mut apps = Vec::new();

        // 1. Always offer Full Remote Desktop entry first
        apps.push(RemoteAppSummary {
            bundle_id: FULL_DESKTOP_BUNDLE_ID.to_string(),
            name: format!(
                "{} ({})",
                tr("整屏远程桌面", "Full Remote Desktop"),
                if host_name.is_empty() { "Linux" } else { &host_name }
            ),
            pid: 0,
            window_count: 1,
            icon_png_b64: String::new(),
            is_installed_only: false,
            mru_rank: 1,
            windows: vec![RemoteAppWindowBrief {
                window_id: FULL_DESKTOP_WINDOW_ID,
                title: tr("整屏桌面", "Full Desktop").to_string(),
                is_minimized: false,
                is_fullscreen: true,
                location_hint: String::new(),
            }],
            english_name: "Full Remote Desktop".to_string(),
            cannot_quit: true,
            zoom_steps: 0,
            is_zoomable: false,
        });

        let live_windows = self.enumerate_current_windows(&HashSet::new());
        let catalog = self.catalog.lock().expect("catalog lock");

        // Group MAIN + DIALOG windows by matched app_id or process name
        let mut grouped: HashMap<String, RemoteAppSummary> = HashMap::new();
        let mut running_ids_lc = HashSet::new();

        // Iterate top-to-bottom Z-order for MRU ranking
        for (rank_idx, win) in live_windows.iter().rev().enumerate() {
            if win.kind == 2 {
                continue; // Skip transient menus in app library
            }
            let matched = catalog.match_window(&win.wm_class, &win.gtk_app_id, win.pid);
            let app_id = matched
                .map(|m| m.app_id.clone())
                .or_else(|| {
                    if !win.gtk_app_id.is_empty() {
                        Some(win.gtk_app_id.clone())
                    } else if !win.wm_class.is_empty() {
                        Some(win.wm_class.clone())
                    } else {
                        process_comm_name(win.pid)
                    }
                })
                .unwrap_or_else(|| format!("x11-win-{}", win.window_id));

            running_ids_lc.insert(app_id.to_ascii_lowercase());

            let entry = grouped.entry(app_id.clone()).or_insert_with(|| {
                let (disp_name, en_name, icon_b64, zoomable) = if let Some(m) = matched {
                    (
                        m.display_name(prefer_zh),
                        m.name_en.clone(),
                        resolve_icon_png_b64(&m.icon_name),
                        m.is_zoomable,
                    )
                } else {
                    let fallback_name = if !win.wm_class.is_empty() {
                        win.wm_class.clone()
                    } else if !win.title.is_empty() {
                        win.title.clone()
                    } else {
                        app_id.clone()
                    };
                    (
                        fallback_name.clone(),
                        fallback_name,
                        String::new(),
                        is_zoomable_app_identifier(&app_id),
                    )
                };

                RemoteAppSummary {
                    bundle_id: app_id.clone(),
                    name: disp_name,
                    pid: win.pid,
                    window_count: 0,
                    icon_png_b64: icon_b64,
                    is_installed_only: false,
                    mru_rank: (rank_idx + 2) as u32,
                    windows: Vec::new(),
                    english_name: en_name,
                    cannot_quit: false,
                    zoom_steps: self.mobile_vp.remembered_zoom_steps(&app_id),
                    is_zoomable: zoomable,
                }
            });

            entry.window_count += 1;
            entry.windows.push(RemoteAppWindowBrief {
                window_id: win.window_id,
                title: if win.title.is_empty() {
                    entry.name.clone()
                } else {
                    win.title.clone()
                },
                is_minimized: win.is_minimized,
                is_fullscreen: win.is_fullscreen,
                location_hint: String::new(),
            });
        }

        let mut running_list: Vec<RemoteAppSummary> = grouped.into_values().collect();
        running_list.sort_by_key(|a| a.mru_rank);
        apps.extend(running_list);

        if include_installed {
            for item in catalog.entries() {
                if running_ids_lc.contains(&item.app_id.to_ascii_lowercase()) {
                    continue;
                }
                apps.push(RemoteAppSummary {
                    bundle_id: item.app_id.clone(),
                    name: item.display_name(prefer_zh),
                    pid: 0,
                    window_count: 0,
                    icon_png_b64: resolve_icon_png_b64(&item.icon_name),
                    is_installed_only: true,
                    mru_rank: 0,
                    windows: Vec::new(),
                    english_name: item.name_en.clone(),
                    cannot_quit: false,
                    zoom_steps: self.mobile_vp.remembered_zoom_steps(&item.app_id),
                    is_zoomable: item.is_zoomable,
                });
            }
        }

        apps
    }

    fn enumerate_current_windows(&self, tracked_pids: &HashSet<u32>) -> Vec<HostWindowSnapshot> {
        let env = detect_host_environment();
        match env.backend_kind {
            HostBackendKind::X11 => self
                .ensure_x11()
                .and_then(|x| x.list_windows(tracked_pids).ok())
                .unwrap_or_default(),
            HostBackendKind::WaylandGnomeExtension => self
                .ensure_gnome()
                .and_then(|g| g.list_windows().ok().map(|(w, _)| w))
                .unwrap_or_default(),
            HostBackendKind::WaylandPortalStandard => Vec::new(),
        }
    }

    fn handle_start_session(&self, bundle_id: &str, window_id: u32) {
        let env = detect_host_environment();
        let want_full = bundle_id == FULL_DESKTOP_BUNDLE_ID
            || window_id == FULL_DESKTOP_WINDOW_ID
            || env.backend_kind == HostBackendKind::WaylandPortalStandard;

        if bundle_id != FULL_DESKTOP_BUNDLE_ID && !bundle_id.is_empty() {
            // If app has no open windows yet, launch it!
            let live = self.enumerate_current_windows(&HashSet::new());
            let has_open = {
                let cat = self.catalog.lock().expect("catalog lock");
                live.iter().any(|w| {
                    w.window_id == window_id
                        || cat
                            .match_window(&w.wm_class, &w.gtk_app_id, w.pid)
                            .map(|m| m.app_id.eq_ignore_ascii_case(bundle_id))
                            .unwrap_or_else(|| w.wm_class.eq_ignore_ascii_case(bundle_id))
                })
            };
            if !has_open {
                let _ = self.catalog.lock().expect("catalog").launch_app(bundle_id);
            }
        }

        if want_full {
            let is_wayland = matches!(
                env.backend_kind,
                HostBackendKind::WaylandPortalStandard | HostBackendKind::WaylandGnomeExtension
            );
            let need_portal = {
                let mut sess = self.session.lock().expect("session lock");
                sess.clear_streams();
                sess.is_full_desktop = true;
                is_wayland && sess.wayland_portal.is_none()
            };

            if need_portal {
                match WaylandPortalHandle::start_fullscreen_session() {
                    Ok(portal) => {
                        let mut sess = self.session.lock().expect("session lock");
                        if !sess.is_full_desktop {
                            return;
                        }
                        if sess.wayland_portal.is_none() {
                            sess.wayland_portal = Some(portal);
                        }
                    }
                    Err(err) => {
                        tracing::error!("Wayland Portal start failed: {err}");
                        return;
                    }
                }
            }

            if is_wayland {
                let mut sess = self.session.lock().expect("session lock");
                if !sess.is_full_desktop {
                    return;
                }
                if let Some(ref portal) = sess.wayland_portal {
                    let grant = portal.grant().clone();
                    let params = compute_stream_params(
                        grant.logical_width as f32,
                        grant.logical_height as f32,
                        grant.logical_width,
                        grant.logical_height,
                        self.target_fps.load(Ordering::Relaxed),
                        false,
                        self.dynamic_res.load(Ordering::Relaxed),
                        sess.network_tier,
                        sess.rtt_ms,
                        sess.congestion_level,
                        sess.effective_quality(),
                    );
                    let cb = self.make_video_sender_cb();
                    match PipeWireVideoEncoder::new(
                        FULL_DESKTOP_WINDOW_ID,
                        grant.pipewire_node_id,
                        Some(grant.pipewire_raw_fd),
                        params,
                        cb,
                    ) {
                        Ok(enc) => {
                            sess.wayland_fs_encoder = Some(Arc::new(enc));
                            let topo = vec![WindowTopologyItem {
                                window_id: FULL_DESKTOP_WINDOW_ID,
                                parent_window_id: 0,
                                kind: 0,
                                rel_x: 0.0,
                                rel_y: 0.0,
                                width: grant.logical_width as f32,
                                height: grant.logical_height as f32,
                                scale_factor: 1.0,
                                title: "Linux Wayland Desktop".to_string(),
                                z_order: 0,
                                icon_png_b64: String::new(),
                            }];
                            let _ = self.bridge.send_window_topology(&topo);
                            sess.last_topology = topo;
                        }
                        Err(err) => {
                            tracing::error!("Wayland full-screen encoder init failed: {err}");
                        }
                    }
                }
            }
        } else {
            // Single-App Window Mode (X11 or Ubuntu 26.04 GNOME Wayland)
            let mut sess = self.session.lock().expect("session lock");
            sess.is_full_desktop = false;
            sess.wayland_fs_encoder = None;
            if !bundle_id.is_empty() {
                sess.shared_app_ids.insert(bundle_id.to_ascii_lowercase());
            }
            if window_id > 0 {
                sess.target_window_ids.insert(window_id);
            }
            drop(sess);

            // Unminimize & focus target window so off-screen Pixmap / Wayland buffer renders immediately
            if window_id > 0 {
                if let Some(x11) = self.ensure_x11() {
                    x11.focus_and_unminimize_window(window_id);
                } else if let Some(gnome) = self.ensure_gnome() {
                    gnome.focus_window(window_id);
                }
            }
        }

        self.audio_streamer.set_active_scope(true);
        self.sync_diag_state();
    }

    fn handle_stop_session(&self, window_id: u32) {
        let mut sess = self.session.lock().expect("session lock");
        if window_id == 0 || window_id == FULL_DESKTOP_WINDOW_ID {
            sess.clear_streams();
        } else {
            sess.target_window_ids.remove(&window_id);
            sess.gnome_streams.remove(&window_id);
            if sess.target_window_ids.is_empty() {
                sess.shared_app_ids.clear();
                sess.shared_pids.clear();
            }
        }
        let still_active = sess.has_active_streams();
        drop(sess);

        if !still_active {
            self.audio_streamer.set_active_scope(false);
        }
        self.sync_diag_state();
    }

    fn handle_resize_window(&self, window_id: u32, width: f32, height: f32) {
        if window_id == 0 || window_id == FULL_DESKTOP_WINDOW_ID {
            return;
        }
        let w = (width.round().max(120.0) as u32) & !1;
        let h = (height.round().max(80.0) as u32) & !1;
        if let Some(x11) = self.ensure_x11() {
            x11.resize_window(window_id, w, h);
        } else if let Some(gnome) = self.ensure_gnome() {
            gnome.resize_window(window_id, w, h);
        }
    }

    fn handle_mouse(&self, window_id: u32, x: f32, y: f32, event_type: i32, button: u32) {
        if let Some(x11) = self.ensure_x11() {
            let (rx, ry) = if window_id == FULL_DESKTOP_WINDOW_ID || window_id == 0 {
                (x.round() as i16, y.round() as i16)
            } else if let Some(pt) = x11.window_point_to_root(window_id, x, y) {
                pt
            } else {
                return;
            };
            if event_type == 1 && window_id != FULL_DESKTOP_WINDOW_ID && window_id != 0 {
                // Focus target window on mouse press if not a floating popup menu
                let is_popup = self
                    .session
                    .lock()
                    .ok()
                    .and_then(|s| s.last_snapshots.get(&window_id).map(|w| w.kind == 2))
                    .unwrap_or(false);
                if !is_popup {
                    x11.focus_and_unminimize_window(window_id);
                }
            }
            x11.inject_mouse(rx, ry, event_type, button);
            return;
        }

        // Wayland (Portal / GNOME Bridge)
        let (abs_x, abs_y) = self.resolve_wayland_stage_point(window_id, x, y);
        if event_type == 1 && window_id != FULL_DESKTOP_WINDOW_ID && window_id != 0 {
            if let Some(gnome) = self.ensure_gnome() {
                gnome.focus_window(window_id);
            }
        }
        if let Ok(sess) = self.session.lock() {
            if let Some(ref portal) = sess.wayland_portal {
                portal.send_input(PortalInputCmd::Mouse {
                    abs_x,
                    abs_y,
                    event_type,
                    button,
                });
            }
        }
    }

    fn handle_scroll(&self, window_id: u32, x: f32, y: f32, delta_x: f32, delta_y: f32) {
        if let Some(x11) = self.ensure_x11() {
            let (rx, ry) = if window_id == FULL_DESKTOP_WINDOW_ID || window_id == 0 {
                (x.round() as i16, y.round() as i16)
            } else if let Some(pt) = x11.window_point_to_root(window_id, x, y) {
                pt
            } else {
                return;
            };
            x11.inject_scroll(rx, ry, delta_x, delta_y);
            return;
        }

        let (abs_x, abs_y) = self.resolve_wayland_stage_point(window_id, x, y);
        if let Ok(sess) = self.session.lock() {
            if let Some(ref portal) = sess.wayland_portal {
                portal.send_input(PortalInputCmd::Scroll {
                    abs_x,
                    abs_y,
                    delta_x: delta_x as f64,
                    delta_y: delta_y as f64,
                });
            }
        }
    }

    fn handle_key(&self, window_id: u32, key_code: u32, is_down: bool, modifiers: u32) {
        if let Some(x11) = self.ensure_x11() {
            if is_down && window_id != 0 && window_id != FULL_DESKTOP_WINDOW_ID {
                x11.focus_and_unminimize_window(window_id);
            }
            x11.inject_key(key_code, is_down, modifiers);
            return;
        }

        if is_down && window_id != 0 && window_id != FULL_DESKTOP_WINDOW_ID {
            if let Some(gnome) = self.ensure_gnome() {
                gnome.focus_window(window_id);
            }
        }
        if let Ok(sess) = self.session.lock() {
            if let Some(ref portal) = sess.wayland_portal {
                portal.send_input(PortalInputCmd::Key {
                    cg_keycode: key_code,
                    is_down,
                    wire_modifiers: modifiers,
                });
            }
        }
    }

    fn handle_text_commit(&self, window_id: u32, text: &str) {
        if text.is_empty() {
            return;
        }
        if let Some(x11) = self.ensure_x11() {
            if window_id != 0 && window_id != FULL_DESKTOP_WINDOW_ID {
                x11.focus_and_unminimize_window(window_id);
            }
            x11.inject_text_commit(text);
            return;
        }

        if window_id != 0 && window_id != FULL_DESKTOP_WINDOW_ID {
            if let Some(gnome) = self.ensure_gnome() {
                gnome.focus_window(window_id);
            }
        }
        if let Ok(sess) = self.session.lock() {
            if let Some(ref portal) = sess.wayland_portal {
                portal.send_input(PortalInputCmd::TextCommit {
                    text: text.to_string(),
                });
            }
        }
    }

    fn resolve_wayland_stage_point(&self, window_id: u32, x: f32, y: f32) -> (f64, f64) {
        if window_id != 0 && window_id != FULL_DESKTOP_WINDOW_ID {
            if let Ok(sess) = self.session.lock() {
                if let Some(snap) = sess.last_snapshots.get(&window_id) {
                    return ((snap.x as f64) + (x as f64), (snap.y as f64) + (y as f64));
                }
            }
        }
        (x as f64, y as f64)
    }

    fn handle_mobile_viewport(&self, spec: MobileViewportSpec) {
        let win_snap = if spec.target_window_id > 0 {
            self.enumerate_current_windows(&HashSet::new())
                .into_iter()
                .find(|w| w.window_id == spec.target_window_id)
        } else {
            None
        };
        let app_id = win_snap
            .as_ref()
            .map(|w| {
                if !w.gtk_app_id.is_empty() {
                    w.gtk_app_id.clone()
                } else {
                    w.wm_class.clone()
                }
            })
            .unwrap_or_default();

        if let Some(x11) = self.ensure_x11() {
            let scr = x11.screen_dimensions().unwrap_or((1920, 1080));
            let x11_mr = x11.clone();
            let x11_key = x11;
            self.mobile_vp.apply_spec(
                &spec,
                win_snap.as_ref(),
                scr,
                &app_id,
                move |wid, x, y, w, h| x11_mr.move_resize_window(wid, x, y, w, h),
                move |cg, mods| {
                    x11_key.inject_key(cg, true, mods);
                    x11_key.inject_key(cg, false, mods);
                },
            );
        } else if let Some(gnome) = self.ensure_gnome() {
            let geom = gnome.monitor_geometry();
            let g_mr = gnome;
            self.mobile_vp.apply_spec(
                &spec,
                win_snap.as_ref(),
                (geom.width, geom.height),
                &app_id,
                move |wid, x, y, w, h| g_mr.move_resize_window(wid, x, y, w, h),
                |cg, mods| {
                    self.handle_key(spec.target_window_id, cg, true, mods);
                    self.handle_key(spec.target_window_id, cg, false, mods);
                },
            );
        }
    }

    fn restore_mobile_windows(&self) {
        if let Some(x11) = self.ensure_x11() {
            let x_mr = x11.clone();
            let x_key = x11;
            self.mobile_vp.restore_all(
                move |wid, x, y, w, h| x_mr.move_resize_window(wid, x, y, w, h),
                move |cg, mods| {
                    x_key.inject_key(cg, true, mods);
                    x_key.inject_key(cg, false, mods);
                },
            );
        } else if let Some(gnome) = self.ensure_gnome() {
            self.mobile_vp.restore_all(
                move |wid, x, y, w, h| gnome.move_resize_window(wid, x, y, w, h),
                |_, _| {},
            );
        }
    }

    fn handle_app_action(&self, action: i32, bundle_id: &str, pid: u32, window_id: u32) {
        match action {
            // 0 = LAUNCH_OR_ACTIVATE, 1 = NEW_WINDOW
            0 | 1 => {
                if window_id > 0 && action == 0 {
                    if let Some(x11) = self.ensure_x11() {
                        x11.focus_and_unminimize_window(window_id);
                        return;
                    } else if let Some(gnome) = self.ensure_gnome() {
                        gnome.focus_window(window_id);
                        return;
                    }
                }
                let _ = self.catalog.lock().expect("catalog").launch_app(bundle_id);
            }
            // 2 = CLOSE_WINDOW
            2 => {
                if window_id > 0 {
                    if let Some(x11) = self.ensure_x11() {
                        x11.close_window(window_id);
                    } else if let Some(gnome) = self.ensure_gnome() {
                        gnome.close_window(window_id);
                    }
                }
            }
            // 3 = QUIT_APP, 4 = FORCE_QUIT_APP
            3 | 4 => {
                if pid > 1 {
                    let sig = if action == 4 {
                        libc::SIGKILL
                    } else {
                        libc::SIGTERM
                    };
                    unsafe {
                        let _ = libc::kill(pid as i32, sig);
                    }
                } else if window_id > 0 {
                    if let Some(x11) = self.ensure_x11() {
                        x11.close_window(window_id);
                    } else if let Some(gnome) = self.ensure_gnome() {
                        gnome.close_window(window_id);
                    }
                }
            }
            _ => {}
        }
    }

    fn apply_remote_clipboard_text(&self, content_hash: &str, text: &str) {
        let effective_hash = if content_hash.is_empty() {
            sha256_hex(text.as_bytes())
        } else {
            content_hash.to_string()
        };
        let text_sha = sha256_hex(text.as_bytes());
        if let Ok(mut guard) = self.last_clipboard_hash.lock() {
            if *guard == effective_hash || *guard == text_sha {
                return;
            }
            *guard = text_sha;
        }
        write_system_clipboard_text(text);
    }

    fn clipboard_poll_loop(self: Arc<Self>) {
        while !self.closed.load(Ordering::Relaxed) {
            thread::sleep(Duration::from_millis(650));
            if !self.client_connected.load(Ordering::Relaxed)
                || !self.clipboard_sync_enabled.load(Ordering::Relaxed)
            {
                continue;
            }
            let Some(text) = read_system_clipboard_text() else {
                continue;
            };
            if text.is_empty() {
                continue;
            }
            let hash = sha256_hex(text.as_bytes());
            let changed = if let Ok(mut guard) = self.last_clipboard_hash.lock() {
                if *guard == hash {
                    false
                } else {
                    *guard = hash.clone();
                    true
                }
            } else {
                false
            };
            if changed {
                let _ = self.bridge.send_clipboard_text(&hash, &text);
            }
        }
    }

    fn handle_incoming_file_drop(&self, temp_local_path: &str) {
        let src = PathBuf::from(temp_local_path);
        if !src.is_file() {
            return;
        }
        let dst_dir = dirs::download_dir()
            .or_else(dirs::home_dir)
            .unwrap_or_else(|| PathBuf::from("/tmp"))
            .join("OpenUU");
        let _ = std::fs::create_dir_all(&dst_dir);
        let fname = src
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or("dropped_file");
        let dst = dst_dir.join(fname);
        if std::fs::rename(&src, &dst).is_err() {
            let _ = std::fs::copy(&src, &dst);
        }
        tracing::info!("Saved dropped file to {}", dst.display());
    }

    fn make_video_sender_cb(&self) -> EncodedFrameCallback {
        let br = self.bridge.clone();
        Arc::new(move |codec, flags, wid, ts, rw, rh, data| {
            let _ = br.send_video_frame(codec, flags, wid, ts, rw, rh, data);
        })
    }

    /// Background high-frequency worker driving:
    /// - X11 full-screen & multi-window `XComposite` capture + GStreamer `BgraVideoEncoder`
    /// - GNOME Wayland multi-window topology & per-window PipeWire stream management
    fn x11_and_topology_worker_loop(self: Arc<Self>) {
        let mut x11_slots: HashMap<u32, X11StreamSlot> = HashMap::new();
        let mut encoder_retry_after: HashMap<u32, Instant> = HashMap::new();
        let cb = self.make_video_sender_cb();

        while !self.closed.load(Ordering::Relaxed) {
            let fps = self.target_fps.load(Ordering::Relaxed).clamp(15, 60);
            let tick_start = Instant::now();

            let mut desktop_keyframe = None;
            let mut gnome_keyframes = Vec::new();
            let (is_full, shared_apps, target_wids, tier, rtt, cong, quality) = {
                let mut sess = self.session.lock().expect("session lock");
                if !sess.pending_keyframes.is_empty() {
                    for (&id, slot) in &mut x11_slots {
                        slot.force_kf |= sess.needs_keyframe(id);
                    }
                    if sess.needs_keyframe(FULL_DESKTOP_WINDOW_ID) {
                        desktop_keyframe = sess.wayland_fs_encoder.clone();
                    }
                    for (&id, stream) in &sess.gnome_streams {
                        if sess.needs_keyframe(id) {
                            gnome_keyframes.push(Arc::clone(stream));
                        }
                    }
                    sess.pending_keyframes.clear();
                }
                if let Some(t_cong) = sess.last_congestion_at {
                    if t_cong.elapsed() >= Duration::from_secs(8) && sess.congestion_level > 0 {
                        sess.congestion_level -= 1;
                        sess.last_congestion_at = Some(Instant::now());
                    }
                }
                (
                    sess.is_full_desktop,
                    sess.shared_app_ids.clone(),
                    sess.target_window_ids.clone(),
                    sess.network_tier,
                    sess.rtt_ms,
                    sess.congestion_level,
                    sess.effective_quality(),
                )
            };

            // GStreamer may synchronously dispatch an event. Keep it off the input
            // thread and outside the session mutex.
            if let Some(enc) = desktop_keyframe {
                enc.request_keyframe();
            }
            for stream in gnome_keyframes {
                stream.request_keyframe();
            }

            if !is_full && shared_apps.is_empty() && target_wids.is_empty() {
                x11_slots.clear();
                encoder_retry_after.clear();
                thread::sleep(Duration::from_millis(45));
                continue;
            }

            let dyn_res = self.dynamic_res.load(Ordering::Relaxed);
            let env = detect_host_environment();

            match env.backend_kind {
                HostBackendKind::X11 => {
                    let Some(x11) = self.ensure_x11() else {
                        thread::sleep(Duration::from_millis(80));
                        continue;
                    };

                    if is_full {
                        // X11 Full-Screen Capture
                        x11_slots.retain(|&k, _| k == FULL_DESKTOP_WINDOW_ID);
                        encoder_retry_after.retain(|&k, _| k == FULL_DESKTOP_WINDOW_ID);
                        if let Ok(cap) = x11.capture_fullscreen() {
                            let params = compute_stream_params(
                                cap.width as f32,
                                cap.height as f32,
                                cap.width,
                                cap.height,
                                fps,
                                false,
                                dyn_res,
                                tier,
                                rtt,
                                cong,
                                quality,
                            );

                            let need_recreate = match x11_slots.get_mut(&FULL_DESKTOP_WINDOW_ID) {
                                None => true,
                                Some(slot) => {
                                    slot.last_w != cap.width
                                        || slot.last_h != cap.height
                                        || !slot.encoder.apply_params(params)
                                }
                            };

                            if need_recreate {
                                let in_backoff = encoder_retry_after
                                    .get(&FULL_DESKTOP_WINDOW_ID)
                                    .is_some_and(|t| Instant::now() < *t);
                                if !in_backoff {
                                    x11_slots.remove(&FULL_DESKTOP_WINDOW_ID);
                                    match BgraVideoEncoder::new(
                                        FULL_DESKTOP_WINDOW_ID,
                                        cap.width,
                                        cap.height,
                                        params,
                                        cb.clone(),
                                    ) {
                                        Ok(enc) => {
                                            encoder_retry_after.remove(&FULL_DESKTOP_WINDOW_ID);
                                            x11_slots.insert(
                                                FULL_DESKTOP_WINDOW_ID,
                                                X11StreamSlot {
                                                    encoder: enc,
                                                    last_w: cap.width,
                                                    last_h: cap.height,
                                                    force_kf: true,
                                                },
                                            );
                                        }
                                        Err(err) => {
                                            tracing::error!(
                                                "Failed to create X11 full-screen video encoder: {err}"
                                            );
                                            encoder_retry_after.insert(
                                                FULL_DESKTOP_WINDOW_ID,
                                                Instant::now() + Duration::from_secs(3),
                                            );
                                        }
                                    }
                                    let topo = vec![WindowTopologyItem {
                                        window_id: FULL_DESKTOP_WINDOW_ID,
                                        parent_window_id: 0,
                                        kind: 0,
                                        rel_x: 0.0,
                                        rel_y: 0.0,
                                        width: cap.width as f32,
                                        height: cap.height as f32,
                                        scale_factor: 1.0,
                                        title: "Linux X11 Desktop".to_string(),
                                        z_order: 0,
                                        icon_png_b64: String::new(),
                                    }];
                                    self.publish_topology_if_changed(topo, HashMap::new());
                                }
                            }

                            let mut drop_broken = false;
                            if let Some(slot) = x11_slots.get_mut(&FULL_DESKTOP_WINDOW_ID) {
                                let force = slot.force_kf;
                                slot.force_kf = false;
                                if let Err(err) = slot.encoder.push_bgrx_frame(&cap.bgrx, force) {
                                    tracing::warn!(
                                        "X11 full-screen encoder push failed ({err}); recreating encoder"
                                    );
                                    drop_broken = true;
                                }
                            }
                            if drop_broken {
                                x11_slots.remove(&FULL_DESKTOP_WINDOW_ID);
                            }
                        }
                    } else {
                        // X11 Single-App Multi-Window + Popup/Menu Capture
                        let tracked_pids = self
                            .session
                            .lock()
                            .map(|s| s.shared_pids.clone())
                            .unwrap_or_default();
                        let Ok(all_wins) = x11.list_windows(&tracked_pids) else {
                            thread::sleep(Duration::from_millis(40));
                            continue;
                        };

                        let (selected_wins, topo, pids) =
                            self.select_shared_windows(&all_wins, &shared_apps, &target_wids);
                        let snap_map: HashMap<u32, HostWindowSnapshot> = selected_wins
                            .iter()
                            .map(|w| (w.window_id, w.clone()))
                            .collect();

                        if let Ok(mut sess) = self.session.lock() {
                            sess.shared_pids = pids;
                        }
                        self.publish_topology_if_changed(topo, snap_map);

                        let active_ids: HashSet<u32> =
                            selected_wins.iter().map(|w| w.window_id).collect();
                        x11_slots.retain(|wid, _| active_ids.contains(wid));
                        encoder_retry_after.retain(|wid, _| active_ids.contains(wid));

                        for win in &selected_wins {
                            if win.is_minimized {
                                x11.focus_and_unminimize_window(win.window_id);
                            }
                            let Ok(cap) = x11.capture_window(win.window_id) else {
                                continue;
                            };
                            let params = compute_stream_params(
                                cap.width as f32,
                                cap.height as f32,
                                cap.width,
                                cap.height,
                                fps,
                                win.kind == 2,
                                dyn_res,
                                tier,
                                rtt,
                                cong,
                                quality,
                            );

                            let need_recreate = match x11_slots.get_mut(&win.window_id) {
                                None => true,
                                Some(slot) => {
                                    slot.last_w != cap.width
                                        || slot.last_h != cap.height
                                        || !slot.encoder.apply_params(params)
                                }
                            };

                            if need_recreate {
                                let in_backoff = encoder_retry_after
                                    .get(&win.window_id)
                                    .is_some_and(|t| Instant::now() < *t);
                                if !in_backoff {
                                    x11_slots.remove(&win.window_id);
                                    match BgraVideoEncoder::new(
                                        win.window_id,
                                        cap.width,
                                        cap.height,
                                        params,
                                        cb.clone(),
                                    ) {
                                        Ok(enc) => {
                                            encoder_retry_after.remove(&win.window_id);
                                            x11_slots.insert(
                                                win.window_id,
                                                X11StreamSlot {
                                                    encoder: enc,
                                                    last_w: cap.width,
                                                    last_h: cap.height,
                                                    force_kf: true,
                                                },
                                            );
                                        }
                                        Err(err) => {
                                            tracing::error!(
                                                "Failed to create X11 video encoder for window {}: {err}",
                                                win.window_id
                                            );
                                            encoder_retry_after.insert(
                                                win.window_id,
                                                Instant::now() + Duration::from_secs(3),
                                            );
                                        }
                                    }
                                }
                            }

                            let mut drop_broken = false;
                            if let Some(slot) = x11_slots.get_mut(&win.window_id) {
                                let force = slot.force_kf;
                                slot.force_kf = false;
                                if let Err(err) = slot.encoder.push_bgrx_frame(&cap.bgrx, force) {
                                    tracing::warn!(
                                        "X11 video encoder push failed for window {} ({err}); recreating encoder",
                                        win.window_id
                                    );
                                    drop_broken = true;
                                }
                            }
                            if drop_broken {
                                x11_slots.remove(&win.window_id);
                            }
                        }
                    }
                }
                HostBackendKind::WaylandGnomeExtension if !is_full => {
                    if let Some(gnome) = self.ensure_gnome() {
                        if let Ok((all_wins, mutter_ids)) = gnome.list_windows() {
                            let (selected_wins, topo, pids) =
                                self.select_shared_windows(&all_wins, &shared_apps, &target_wids);
                            let snap_map: HashMap<u32, HostWindowSnapshot> = selected_wins
                                .iter()
                                .map(|w| (w.window_id, w.clone()))
                                .collect();
                            let mon = gnome.monitor_geometry();

                            // Ensure Portal input (+ fallback monitor stream) is initialized once
                            // per session without holding the session lock across D-Bus prompts.
                            let need_portal = {
                                let mut sess = self.session.lock().expect("session lock");
                                if sess.wayland_portal.is_none() && !sess.wayland_portal_attempted {
                                    sess.wayland_portal_attempted = true;
                                    true
                                } else {
                                    false
                                }
                            };
                            if need_portal {
                                match WaylandPortalHandle::start_fullscreen_session() {
                                    Ok(portal) => {
                                        let mut sess = self.session.lock().expect("session lock");
                                        if sess.wayland_portal.is_none() {
                                            sess.wayland_portal = Some(portal);
                                        }
                                    }
                                    Err(err) => {
                                        tracing::warn!(
                                            "Wayland Portal input/fallback init failed: {err}"
                                        );
                                    }
                                }
                            }

                            let mut sess = self.session.lock().expect("session lock");
                            sess.shared_pids = pids;
                            let active_ids: HashSet<u32> =
                                selected_wins.iter().map(|w| w.window_id).collect();
                            sess.gnome_streams.retain(|wid, _| active_ids.contains(wid));
                            let portal_grant =
                                sess.wayland_portal.as_ref().map(|p| p.grant().clone());

                            let mut updates = Vec::new();
                            for win in &selected_wins {
                                let params = compute_stream_params(
                                    win.width as f32,
                                    win.height as f32,
                                    win.width,
                                    win.height,
                                    fps,
                                    win.kind == 2,
                                    dyn_res,
                                    tier,
                                    rtt,
                                    cong,
                                    quality,
                                );
                                if let Some(existing) = sess.gnome_streams.get(&win.window_id) {
                                    updates.push((Arc::clone(existing), win, params));
                                    continue;
                                }
                                let mid = mutter_ids
                                    .get(&win.window_id)
                                    .copied()
                                    .unwrap_or(win.window_id as u64);

                                let stream_res = gnome
                                    .try_start_mutter_window_stream(
                                        win.window_id,
                                        mid,
                                        params,
                                        cb.clone(),
                                    )
                                    .or_else(|_| {
                                        let grant = portal_grant
                                            .as_ref()
                                            .ok_or_else(|| "no portal grant".to_string())?;
                                        gnome.focus_window(win.window_id);
                                        GnomeWindowStreamHandle::new_portal_cropped(
                                            win.window_id,
                                            grant.pipewire_node_id,
                                            grant.pipewire_raw_fd,
                                            grant.logical_width,
                                            grant.logical_height,
                                            win,
                                            params,
                                            cb.clone(),
                                        )
                                    });

                                match stream_res {
                                    Ok(handle) => {
                                        sess.gnome_streams.insert(win.window_id, Arc::new(handle));
                                    }
                                    Err(err) => {
                                        tracing::warn!(
                                            "Failed to start GNOME window stream for {}: {err}",
                                            win.window_id
                                        );
                                    }
                                }
                            }
                            drop(sess);
                            for (stream, win, params) in updates {
                                stream.update_crop(mon.stage_width, mon.stage_height, win);
                                stream.apply_params(params);
                            }
                            self.publish_topology_if_changed(topo, snap_map);
                        }
                    }
                    thread::sleep(Duration::from_millis(120));
                    continue;
                }
                _ => {
                    // Reconfigure downstream GStreamer elements without reopening the portal.
                    let desktop = self.session.lock().ok().and_then(|sess| {
                        let enc = sess.wayland_fs_encoder.clone()?;
                        let grant = sess.wayland_portal.as_ref()?.grant();
                        Some((enc, grant.logical_width, grant.logical_height))
                    });
                    if let Some((encoder, w, h)) = desktop {
                        encoder.apply_params(compute_stream_params(
                            w as f32, h as f32, w, h, fps, false, dyn_res, tier, rtt, cong, quality,
                        ));
                    }
                    thread::sleep(Duration::from_millis(120));
                    continue;
                }
            }

            // appsrc caps describe the stream but do not pace live X11 capture.
            let rates = x11_slots.values().map(|slot| slot.encoder.params().fps);
            // The capture loop is shared. A fast popup must not drive the
            // locked full-size stream above its per-frame bandwidth budget.
            let effective_fps = if quality.mode == LOCKED_ORIGINAL {
                rates.min()
            } else {
                rates.max()
            }
            .unwrap_or(fps);
            let frame_budget = Duration::from_micros(1_000_000 / u64::from(effective_fps));
            let elapsed = tick_start.elapsed();
            if elapsed < frame_budget {
                self.wait_capture_budget(frame_budget - elapsed);
            }
        }
    }

    fn select_shared_windows(
        &self,
        all_wins: &[HostWindowSnapshot],
        shared_apps: &HashSet<String>,
        target_wids: &HashSet<u32>,
    ) -> (
        Vec<HostWindowSnapshot>,
        Vec<WindowTopologyItem>,
        HashSet<u32>,
    ) {
        let cat = self.catalog.lock().expect("catalog");
        let mut matched_pids = HashSet::new();
        let mut main_wins = Vec::new();

        for w in all_wins {
            let app_match = cat
                .match_window(&w.wm_class, &w.gtk_app_id, w.pid)
                .map(|m| m.app_id.to_ascii_lowercase())
                .unwrap_or_else(|| {
                    if !w.gtk_app_id.is_empty() {
                        w.gtk_app_id.to_ascii_lowercase()
                    } else {
                        w.wm_class.to_ascii_lowercase()
                    }
                });

            if target_wids.contains(&w.window_id)
                || (!app_match.is_empty() && shared_apps.contains(&app_match))
            {
                if w.pid > 0 {
                    matched_pids.insert(w.pid);
                }
                main_wins.push(w.clone());
            }
        }

        // Also include transient dialogs & floating menus belonging to matched main windows / PIDs
        let main_id_map: HashMap<u32, (i32, i32)> = main_wins
            .iter()
            .filter(|w| w.kind == 0)
            .map(|w| (w.window_id, (w.x, w.y)))
            .collect();
        let fallback_parent = main_wins.first().map(|w| (w.window_id, w.x, w.y));

        let mut selected = main_wins;
        for w in all_wins {
            if selected.iter().any(|s| s.window_id == w.window_id) {
                continue;
            }
            let belongs = (w.parent_window_id != 0 && main_id_map.contains_key(&w.parent_window_id))
                || (w.kind != 0 && w.pid > 0 && matched_pids.contains(&w.pid));
            if belongs {
                selected.push(w.clone());
            }
        }

        let mut topo = Vec::with_capacity(selected.len());
        for w in &selected {
            let (parent_id, rel_x, rel_y) = if w.kind == 0 {
                (0, 0.0, 0.0)
            } else if let Some(&(px, py)) = main_id_map.get(&w.parent_window_id) {
                (w.parent_window_id, (w.x - px) as f32, (w.y - py) as f32)
            } else if let Some((fid, fx, fy)) = fallback_parent {
                if fid != w.window_id {
                    (fid, (w.x - fx) as f32, (w.y - fy) as f32)
                } else {
                    (0, 0.0, 0.0)
                }
            } else {
                (0, 0.0, 0.0)
            };

            topo.push(WindowTopologyItem {
                window_id: w.window_id,
                parent_window_id: parent_id,
                kind: if parent_id == 0 { 0 } else { w.kind },
                rel_x,
                rel_y,
                width: w.width as f32,
                height: w.height as f32,
                scale_factor: 1.0,
                title: w.title.clone(),
                z_order: w.z_order,
                icon_png_b64: String::new(),
            });
        }

        (selected, topo, matched_pids)
    }

    fn publish_topology_if_changed(
        &self,
        topo: Vec<WindowTopologyItem>,
        snapshots: HashMap<u32, HostWindowSnapshot>,
    ) {
        let mut changed = false;
        if let Ok(mut sess) = self.session.lock() {
            sess.last_snapshots = snapshots;
            if sess.last_topology != topo {
                sess.last_topology = topo.clone();
                changed = true;
            }
        }
        if changed {
            let _ = self.bridge.send_window_topology(&topo);
            self.sync_diag_state();
        }
    }
}

impl HostUiController for HostSessionCoordinator {
    fn active_pin(&self) -> String {
        self.active_pin
            .lock()
            .map(|g| g.clone())
            .unwrap_or_default()
    }

    fn active_port(&self) -> u16 {
        self.bound_port.load(Ordering::Relaxed) as u16
    }

    fn is_running(&self) -> bool {
        self.running.load(Ordering::Relaxed)
    }

    fn set_enabled(&self, enabled: bool) -> Result<(), String> {
        if enabled {
            if self.running.load(Ordering::Relaxed) {
                return Ok(());
            }
            let pin_hint = self.active_pin();
            let (port, pin) = self.bridge.start_host(self.bind_port_pref, &pin_hint)?;
            self.bound_port.store(port as u32, Ordering::Relaxed);
            if let Ok(mut g) = self.active_pin.lock() {
                *g = pin;
            }
            self.running.store(true, Ordering::Relaxed);
            self.sync_diag_state();
            Ok(())
        } else {
            if self.running.swap(false, Ordering::Relaxed) {
                self.on_client_disconnected();
                self.bridge.stop_host();
            }
            Ok(())
        }
    }

    fn regenerate_pin(&self, strong: bool) -> String {
        let new_pin = CoreBridge::generate_access_code(strong);
        if let Ok(mut g) = self.active_pin.lock() {
            *g = new_pin.clone();
        }
        if self.running.load(Ordering::Relaxed) {
            self.bridge.stop_host();
            self.on_client_disconnected();
            if let Ok((port, pin)) = self.bridge.start_host(self.bind_port_pref, &new_pin) {
                self.bound_port.store(port as u32, Ordering::Relaxed);
                if let Ok(mut g) = self.active_pin.lock() {
                    *g = pin.clone();
                }
                return pin;
            }
        }
        new_pin
    }

    fn set_stream_tuning(&self, target_fps: u32, dynamic_res: bool) {
        self.target_fps
            .store(target_fps.clamp(20, 60), Ordering::Relaxed);
        self.dynamic_res.store(dynamic_res, Ordering::Relaxed);
        self.sync_diag_state();
    }
}

fn read_system_clipboard_text() -> Option<String> {
    let candidates: &[(&str, &[&str])] = if std::env::var("WAYLAND_DISPLAY")
        .map(|s| !s.is_empty())
        .unwrap_or(false)
    {
        &[
            ("wl-paste", &["--no-newline", "--type", "text/plain;charset=utf-8"]),
            ("xclip", &["-o", "-selection", "clipboard"]),
            ("xsel", &["--clipboard", "--output"]),
        ]
    } else {
        &[
            ("xclip", &["-o", "-selection", "clipboard"]),
            ("xsel", &["--clipboard", "--output"]),
        ]
    };
    for (bin, args) in candidates {
        if let Ok(out) = Command::new(bin)
            .args(*args)
            .stdin(Stdio::null())
            .stderr(Stdio::null())
            .output()
        {
            if out.status.success() {
                let s = String::from_utf8_lossy(&out.stdout).to_string();
                if !s.is_empty() {
                    return Some(s);
                }
            }
        }
    }
    None
}

fn write_system_clipboard_text(text: &str) {
    let candidates: &[(&str, &[&str])] = if std::env::var("WAYLAND_DISPLAY")
        .map(|s| !s.is_empty())
        .unwrap_or(false)
    {
        &[
            ("wl-copy", &[]),
            ("xclip", &["-i", "-selection", "clipboard"]),
            ("xsel", &["--clipboard", "--input"]),
        ]
    } else {
        &[
            ("xclip", &["-i", "-selection", "clipboard"]),
            ("xsel", &["--clipboard", "--input"]),
        ]
    };
    for (bin, args) in candidates {
        // Redirect stdout/stderr to null so xclip's background SelectionRequest daemon
        // does not keep our pipes open when waiting on the child process.
        if let Ok(mut child) = Command::new(bin)
            .args(*args)
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
        {
            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(text.as_bytes());
            }
            if let Ok(status) = child.wait() {
                if status.success() {
                    return;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn relay_budget_limits_adaptive_presets_and_resets_without_mutating_client_quality() {
        let event = serde_json::from_str::<ControlEvent>(
            r#"{"type":"relay_budget","max_long_edge":1600,"max_fps":25,"max_bitrate_kbps":3200}"#,
        )
        .unwrap();
        let ControlEvent::RelayBudget(budget) = event else {
            panic!("unexpected event")
        };
        let mut session = HostActiveSession::default();
        session.set_network_tier(StreamNetworkTier::WanRelay);
        session.record_congestion(11, Instant::now());
        assert_eq!(session.congestion_level, 1);
        session.set_relay_budget(budget);
        session.set_network_tier(StreamNetworkTier::WanRelay); // RTT refresh
        session.record_congestion(22, Instant::now());
        assert!(session.needs_keyframe(11) && session.needs_keyframe(22));
        assert_eq!(session.congestion_level, 0);
        assert_eq!(session.relay_budget, budget);
        let params = |s: &HostActiveSession, popup| {
            compute_stream_params(
                2560.0,
                1440.0,
                2560,
                1440,
                60,
                popup,
                false,
                s.network_tier,
                50,
                s.congestion_level,
                s.effective_quality(),
            )
        };
        for mode in 0..=4 {
            session.quality.mode = mode;
            for popup in [false, true] {
                let p = params(&session, popup);
                assert!(p.enc_w <= 1600 && p.fps <= 25 && p.bitrate_kbps <= 3200);
                assert_eq!((p.reported_w, p.reported_h), (5120, 2880));
            }
        }
        session.quality = ClientStreamQualityConfig {
            mode: 1,
            max_long_edge: 1280,
            max_bitrate_kbps: 1400,
            ..Default::default()
        };
        let p = params(&session, false);
        assert_eq!((p.enc_w, p.fps, p.bitrate_kbps), (1280, 25, 1400));
        session.set_relay_budget(RelayBudget {
            max_long_edge: 960,
            max_fps: 15,
            max_bitrate_kbps: 500,
        });
        let p = params(&session, false);
        assert_eq!((p.enc_w, p.fps, p.bitrate_kbps), (960, 15, 500));
        session.set_network_tier(StreamNetworkTier::WanDirect);
        assert_eq!(session.relay_budget, RelayBudget::default());
        session.set_relay_budget(budget);
        assert_eq!(session.effective_quality(), session.quality);
        session.quality = ClientStreamQualityConfig::preset(LOCKED_ORIGINAL);
        assert_eq!(session.effective_quality().max_long_edge, 2560);
        assert_eq!(session.effective_quality().max_fps, 25);
        assert_eq!(session.effective_quality().max_bitrate_kbps, 3200);
        session.set_network_tier(StreamNetworkTier::WanRelay);
        assert_eq!(session.effective_quality(), session.quality);
        session.set_relay_budget(budget);
        session.set_relay_budget(RelayBudget::default());
        assert_eq!(session.effective_quality(), session.quality);
        session.set_relay_budget(budget);
        session.reset_network();
        assert_eq!(session.relay_budget, RelayBudget::default());
        assert!(!session.needs_keyframe(11));
    }

    #[test]
    fn each_window_recovers_but_simultaneous_hints_share_one_backoff() {
        let mut session = HostActiveSession::default();
        let now = Instant::now();
        session.record_congestion(11, now);
        session.record_congestion(22, now + Duration::from_millis(50));
        assert_eq!(session.congestion_level, 1);
        assert!(session.needs_keyframe(11) && session.needs_keyframe(22));
        assert!(!session.needs_keyframe(33));
        session.record_congestion(11, now + Duration::from_millis(1500));
        assert_eq!(session.congestion_level, 2);
        session.pending_keyframes.insert(0);
        assert!(session.needs_keyframe(FULL_DESKTOP_WINDOW_ID));
        session.clear_streams();
        assert!(!session.needs_keyframe(11));
    }

    #[test]
    #[ignore = "requires GStreamer H.264 encoding and parsing plugins (e.g. x264enc and h264parse)"]
    fn x11_forced_frame_on_an_idle_window_is_a_keyframe() {
        let params = compute_stream_params(
            640.0,
            360.0,
            640,
            360,
            30,
            false,
            true,
            StreamNetworkTier::WanRelay,
            95,
            0,
            ClientStreamQualityConfig::default(),
        );
        let (tx, rx) = std::sync::mpsc::channel();
        let mut encoder = BgraVideoEncoder::new(
            11,
            640,
            360,
            params,
            Arc::new(move |_, flags, _, _, _, _, _| {
                let _ = tx.send(flags & crate::models::VIDEO_FLAG_KEYFRAME != 0);
            }),
        )
        .unwrap();
        let frame = vec![0; 640 * 360 * 4];
        for _ in 0..4 {
            encoder.push_bgrx_frame(&frame, false).unwrap();
            rx.recv_timeout(Duration::from_secs(2)).unwrap();
        }
        assert!(!encoder.push_bgrx_frame(&frame, false).unwrap());
        assert!(encoder.push_bgrx_frame(&frame, true).unwrap());
        assert!(rx.recv_timeout(Duration::from_secs(2)).unwrap());
    }
}
