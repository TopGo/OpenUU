//! Host-side Remote Terminal (PTY / ConPTY) service with credit-based flow control.
//!
//! Zero external crate dependencies:
//! - macOS / Linux: native POSIX PTY (`posix_openpt` / `grantpt` / `unlockpt` / `ptsname` / `TIOCSWINSZ`).
//! - Windows: native ConPTY (`CreatePseudoConsole` / `ResizePseudoConsole` / `CreateProcessW`).
//!
//! Every terminal session is bounded by a per-session send credit window (`INITIAL_TERM_CREDIT`),
//! so runaway output (`yes`, `find /`) applies clean backpressure to the child PTY without ever
//! head-of-line blocking mouse/keyboard/control frames on QUIC or WebRTC DataChannels.

use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex};

use bytes::Bytes;
use tokio::sync::mpsc;
use tracing::{debug, warn};

use crate::protocol::{encode_control, pb};

/// Initial credit window granted to each new PTY session (256 KiB).
pub const INITIAL_TERM_CREDIT: usize = 256 * 1024;
/// Maximum credit cap to prevent unbounded accumulation.
const MAX_TERM_CREDIT: usize = 1024 * 1024;
/// Maximum chunk size emitted per `TermData` control frame (8 KiB).
const TERM_READ_CHUNK: usize = 8 * 1024;
/// Maximum concurrent terminals per connected peer session.
const MAX_CONCURRENT_TERMS: usize = 16;

pub fn supports_remote_terminal() -> bool {
    cfg!(any(target_os = "macos", target_os = "linux", target_os = "windows"))
}

struct FlowWindow {
    credit: Mutex<usize>,
    cv: Condvar,
    closed: AtomicBool,
}

impl FlowWindow {
    fn new(initial: usize) -> Self {
        Self {
            credit: Mutex::new(initial),
            cv: Condvar::new(),
            closed: AtomicBool::new(false),
        }
    }

    fn consume_or_wait(&self, want: usize) -> bool {
        let mut guard = match self.credit.lock() {
            Ok(g) => g,
            Err(_) => return false,
        };
        while *guard == 0 {
            if self.closed.load(Ordering::Acquire) {
                return false;
            }
            guard = match self.cv.wait(guard) {
                Ok(g) => g,
                Err(_) => return false,
            };
        }
        if self.closed.load(Ordering::Acquire) {
            return false;
        }
        *guard = guard.saturating_sub(want);
        true
    }

    fn add_credit(&self, bytes: usize) {
        if let Ok(mut guard) = self.credit.lock() {
            *guard = guard.saturating_add(bytes).min(MAX_TERM_CREDIT);
            self.cv.notify_all();
        }
    }

    fn close(&self) {
        self.closed.store(true, Ordering::Release);
        self.cv.notify_all();
    }
}

struct ActivePty {
    backend: PlatformPty,
    flow: Arc<FlowWindow>,
}

/// Manages all interactive PTY sessions for a single connected `PeerSession`.
/// Dropping `PtyManager` immediately kills and cleans up all child shells.
pub struct PtyManager {
    enabled: bool,
    sessions: Mutex<HashMap<u32, ActivePty>>,
    ctrl_tx: mpsc::Sender<(Bytes, bool)>,
}

impl PtyManager {
    pub fn new(enabled: bool, ctrl_tx: mpsc::Sender<(Bytes, bool)>) -> Self {
        Self {
            enabled,
            sessions: Mutex::new(HashMap::new()),
            ctrl_tx,
        }
    }

    pub fn open(&self, req: &pb::TermOpenRequest) -> pb::TermOpenResponse {
        if !supports_remote_terminal() {
            return pb::TermOpenResponse {
                term_id: req.term_id,
                ok: false,
                error: "Remote terminal is not supported on this Host OS".into(),
                shell_name: String::new(),
                cwd: String::new(),
            };
        }
        if !self.enabled {
            return pb::TermOpenResponse {
                term_id: req.term_id,
                ok: false,
                error: "Remote terminal is disabled on this Host (enable it in Security & Permissions)".into(),
                shell_name: String::new(),
                cwd: String::new(),
            };
        }

        let cols = req.cols.clamp(20, 500) as u16;
        let rows = req.rows.clamp(5, 200) as u16;
        let cwd = resolve_initial_cwd(&req.cwd);

        {
            let Ok(guard) = self.sessions.lock() else {
                return pb::TermOpenResponse {
                    term_id: req.term_id,
                    ok: false,
                    error: "Internal PTY lock error".into(),
                    shell_name: String::new(),
                    cwd: String::new(),
                };
            };
            if guard.len() >= MAX_CONCURRENT_TERMS && !guard.contains_key(&req.term_id) {
                return pb::TermOpenResponse {
                    term_id: req.term_id,
                    ok: false,
                    error: format!("Maximum concurrent terminals ({MAX_CONCURRENT_TERMS}) reached"),
                    shell_name: String::new(),
                    cwd: String::new(),
                };
            }
        }

        let flow = Arc::new(FlowWindow::new(INITIAL_TERM_CREDIT));
        let term_id = req.term_id;
        let ctrl_tx = self.ctrl_tx.clone();
        let flow_reader = Arc::clone(&flow);

        match PlatformPty::spawn(term_id, cols, rows, &req.shell, &cwd, flow_reader, ctrl_tx) {
            Ok((backend, shell_name)) => {
                if let Ok(mut guard) = self.sessions.lock() {
                    if let Some(old) = guard.remove(&term_id) {
                        old.flow.close();
                        old.backend.kill();
                    }
                    guard.insert(term_id, ActivePty { backend, flow });
                }
                pb::TermOpenResponse {
                    term_id,
                    ok: true,
                    error: String::new(),
                    shell_name,
                    cwd: cwd.to_string_lossy().to_string(),
                }
            }
            Err(err) => pb::TermOpenResponse {
                term_id,
                ok: false,
                error: err,
                shell_name: String::new(),
                cwd: String::new(),
            },
        }
    }

    pub fn write_input(&self, term_id: u32, data: &[u8]) {
        if let Ok(guard) = self.sessions.lock() {
            if let Some(pty) = guard.get(&term_id) {
                if let Err(e) = pty.backend.write(data) {
                    debug!(term_id, "PTY stdin write failed: {e}");
                }
            }
        }
    }

    pub fn resize(&self, term_id: u32, cols: u32, rows: u32) {
        let cols = cols.clamp(20, 500) as u16;
        let rows = rows.clamp(5, 200) as u16;
        if let Ok(guard) = self.sessions.lock() {
            if let Some(pty) = guard.get(&term_id) {
                let _ = pty.backend.resize(cols, rows);
            }
        }
    }

    pub fn add_credit(&self, term_id: u32, bytes: u32) {
        if let Ok(guard) = self.sessions.lock() {
            if let Some(pty) = guard.get(&term_id) {
                pty.flow.add_credit(bytes as usize);
            }
        }
    }

    pub fn close(&self, term_id: u32) {
        if let Ok(mut guard) = self.sessions.lock() {
            if let Some(pty) = guard.remove(&term_id) {
                pty.flow.close();
                pty.backend.kill();
            }
        }
    }

    pub fn close_all(&self) {
        if let Ok(mut guard) = self.sessions.lock() {
            for (_, pty) in guard.drain() {
                pty.flow.close();
                pty.backend.kill();
            }
        }
    }
}

impl Drop for PtyManager {
    fn drop(&mut self) {
        self.close_all();
    }
}

fn resolve_initial_cwd(requested: &str) -> PathBuf {
    let trimmed = requested.trim();
    if !trimmed.is_empty() {
        let p = PathBuf::from(trimmed);
        if p.is_dir() {
            return p;
        }
    }
    dirs::home_dir()
        .or_else(|| std::env::current_dir().ok())
        .unwrap_or_else(|| PathBuf::from(if cfg!(windows) { "C:\\" } else { "/" }))
}

fn send_ctrl_envelope(ctrl_tx: &mpsc::Sender<(Bytes, bool)>, env: pb::ControlEnvelope) -> bool {
    let Ok(framed) = encode_control(&env) else {
        return false;
    };
    ctrl_tx.blocking_send((framed, false)).is_ok()
}

// ============================================================================
// Unix POSIX PTY Backend (macOS & Linux)
// ============================================================================

#[cfg(any(target_os = "macos", target_os = "linux"))]
mod platform_impl {
    use super::*;
    use std::ffi::{CStr, CString};
    use std::os::unix::process::CommandExt;
    use std::process::{Child, Command};

    #[repr(C)]
    struct Winsize {
        ws_row: u16,
        ws_col: u16,
        ws_xpixel: u16,
        ws_ypixel: u16,
    }

    #[cfg(target_os = "macos")]
    const O_RDWR: i32 = 0x0002;
    #[cfg(target_os = "macos")]
    const O_NOCTTY: i32 = 0x20000;
    #[cfg(target_os = "macos")]
    const TIOCSWINSZ: u64 = 0x8008_7467;
    #[cfg(target_os = "macos")]
    const TIOCSCTTY: u64 = 0x2000_7461;

    #[cfg(target_os = "linux")]
    const O_RDWR: i32 = 0x0002;
    #[cfg(target_os = "linux")]
    const O_NOCTTY: i32 = 0x0100;
    #[cfg(target_os = "linux")]
    const TIOCSWINSZ: u64 = 0x5414;
    #[cfg(target_os = "linux")]
    const TIOCSCTTY: u64 = 0x540E;

    extern "C" {
        fn posix_openpt(flags: i32) -> i32;
        fn grantpt(fd: i32) -> i32;
        fn unlockpt(fd: i32) -> i32;
        fn ptsname(fd: i32) -> *const std::os::raw::c_char;
        fn open(path: *const std::os::raw::c_char, oflag: i32, ...) -> i32;
        fn close(fd: i32) -> i32;
        fn read(fd: i32, buf: *mut std::ffi::c_void, count: usize) -> isize;
        fn write(fd: i32, buf: *const std::ffi::c_void, count: usize) -> isize;
        fn dup2(oldfd: i32, newfd: i32) -> i32;
        fn setsid() -> i32;
        fn ioctl(fd: i32, request: u64, ...) -> i32;
        fn kill(pid: i32, sig: i32) -> i32;
    }

    const SIGHUP: i32 = 1;

    pub(super) struct PlatformPty {
        master_fd: Mutex<Option<i32>>,
        child_pid: i32,
        closed: Arc<AtomicBool>,
    }

    impl PlatformPty {
        pub(super) fn spawn(
            term_id: u32,
            cols: u16,
            rows: u16,
            requested_shell: &str,
            cwd: &PathBuf,
            flow: Arc<FlowWindow>,
            ctrl_tx: mpsc::Sender<(Bytes, bool)>,
        ) -> std::result::Result<(Self, String), String> {
            let master_fd = unsafe { posix_openpt(O_RDWR | O_NOCTTY) };
            if master_fd < 0 {
                return Err("posix_openpt failed".into());
            }
            if unsafe { grantpt(master_fd) } != 0 || unsafe { unlockpt(master_fd) } != 0 {
                unsafe { close(master_fd) };
                return Err("grantpt/unlockpt failed".into());
            }
            let slave_ptr = unsafe { ptsname(master_fd) };
            if slave_ptr.is_null() {
                unsafe { close(master_fd) };
                return Err("ptsname failed".into());
            }
            let slave_cstr = unsafe { CStr::from_ptr(slave_ptr) }.to_owned();
            let slave_fd = unsafe { open(slave_cstr.as_ptr(), O_RDWR | O_NOCTTY) };
            if slave_fd < 0 {
                unsafe { close(master_fd) };
                return Err("failed to open PTY slave device".into());
            }

            let ws = Winsize {
                ws_row: rows,
                ws_col: cols,
                ws_xpixel: 0,
                ws_ypixel: 0,
            };
            unsafe {
                let _ = ioctl(master_fd, TIOCSWINSZ, &ws);
                let _ = ioctl(slave_fd, TIOCSWINSZ, &ws);
            }

            let shell = pick_unix_shell(requested_shell);
            let shell_name = PathBuf::from(&shell)
                .file_name()
                .map(|n| n.to_string_lossy().to_string())
                .unwrap_or_else(|| shell.clone());

            let mut cmd = Command::new(&shell);
            // Launch interactive shell (avoid `-l` overriding explicit `cwd` on some shells)
            if shell_name == "zsh" || shell_name == "bash" {
                cmd.arg("-i");
            }
            cmd.current_dir(cwd);
            cmd.env("TERM", "xterm-256color");
            cmd.env("COLORTERM", "truecolor");
            if std::env::var_os("LANG").is_none() {
                cmd.env("LANG", "en_US.UTF-8");
            }

            let slave_for_child = slave_fd;
            let master_for_child = master_fd;
            // SAFETY: pre_exec runs in the forked child before exec and only calls async-signal-safe syscalls.
            unsafe {
                cmd.pre_exec(move || {
                    close(master_for_child);
                    setsid();
                    let _ = ioctl(slave_for_child, TIOCSCTTY, 0 as std::os::raw::c_int);
                    dup2(slave_for_child, 0);
                    dup2(slave_for_child, 1);
                    dup2(slave_for_child, 2);
                    if slave_for_child > 2 {
                        close(slave_for_child);
                    }
                    Ok(())
                });
            }

            let child = match cmd.spawn() {
                Ok(c) => c,
                Err(e) => {
                    unsafe {
                        close(slave_fd);
                        close(master_fd);
                    }
                    return Err(format!("failed to spawn shell '{shell}': {e}"));
                }
            };
            // Parent does not keep slave fd open so EOF triggers cleanly when child exits.
            unsafe {
                close(slave_fd);
            }

            let child_pid = child.id() as i32;
            let closed = Arc::new(AtomicBool::new(false));
            let closed_reader = Arc::clone(&closed);

            spawn_reader_thread(term_id, master_fd, child, flow, ctrl_tx, closed_reader);

            let _ = CString::new(shell_name.as_str()); // keep import used cleanly
            Ok((
                Self {
                    master_fd: Mutex::new(Some(master_fd)),
                    child_pid,
                    closed,
                },
                shell_name,
            ))
        }

        pub(super) fn write(&self, data: &[u8]) -> std::result::Result<(), String> {
            let fd = match self.master_fd.lock() {
                Ok(g) => *g,
                Err(_) => return Err("pty lock poisoned".into()),
            };
            let Some(fd) = fd else {
                return Err("pty closed".into());
            };
            let mut offset = 0;
            while offset < data.len() {
                let n = unsafe {
                    write(
                        fd,
                        data[offset..].as_ptr() as *const std::ffi::c_void,
                        data.len() - offset,
                    )
                };
                if n <= 0 {
                    return Err("pty write failed".into());
                }
                offset += n as usize;
            }
            Ok(())
        }

        pub(super) fn resize(&self, cols: u16, rows: u16) -> std::result::Result<(), String> {
            let fd = match self.master_fd.lock() {
                Ok(g) => *g,
                Err(_) => return Err("pty lock poisoned".into()),
            };
            let Some(fd) = fd else {
                return Ok(());
            };
            let ws = Winsize {
                ws_row: rows,
                ws_col: cols,
                ws_xpixel: 0,
                ws_ypixel: 0,
            };
            unsafe {
                ioctl(fd, TIOCSWINSZ, &ws);
            }
            Ok(())
        }

        pub(super) fn kill(&self) {
            self.closed.store(true, Ordering::Release);
            if self.child_pid > 0 {
                unsafe {
                    let _ = kill(-self.child_pid, SIGHUP);
                    let _ = kill(self.child_pid, SIGHUP);
                }
            }
            if let Ok(mut guard) = self.master_fd.lock() {
                if let Some(fd) = guard.take() {
                    unsafe {
                        close(fd);
                    }
                }
            }
        }
    }

    fn pick_unix_shell(requested: &str) -> String {
        let req = requested.trim();
        if !req.is_empty() && std::path::Path::new(req).exists() {
            return req.to_string();
        }
        if let Ok(env_shell) = std::env::var("SHELL") {
            if !env_shell.trim().is_empty() && std::path::Path::new(&env_shell).exists() {
                return env_shell;
            }
        }
        for fallback in ["/bin/zsh", "/bin/bash", "/bin/sh"] {
            if std::path::Path::new(fallback).exists() {
                return fallback.to_string();
            }
        }
        "/bin/sh".to_string()
    }

    fn spawn_reader_thread(
        term_id: u32,
        master_fd: i32,
        mut child: Child,
        flow: Arc<FlowWindow>,
        ctrl_tx: mpsc::Sender<(Bytes, bool)>,
        closed: Arc<AtomicBool>,
    ) {
        std::thread::Builder::new()
            .name(format!("openuu-pty-{term_id}"))
            .spawn(move || {
                let mut buf = vec![0u8; TERM_READ_CHUNK];
                let mut seq: u64 = 1;
                loop {
                    if closed.load(Ordering::Acquire) {
                        break;
                    }
                    if !flow.consume_or_wait(TERM_READ_CHUNK) {
                        break;
                    }
                    let n = unsafe {
                        read(
                            master_fd,
                            buf.as_mut_ptr() as *mut std::ffi::c_void,
                            buf.len(),
                        )
                    };
                    if n <= 0 {
                        break;
                    }
                    let n = n as usize;
                    // Return unused credit from this read chunk.
                    if n < TERM_READ_CHUNK {
                        flow.add_credit(TERM_READ_CHUNK - n);
                    }
                    let env = pb::ControlEnvelope {
                        seq: 0,
                        payload: Some(pb::control_envelope::Payload::TermData(pb::TermData {
                            term_id,
                            data: buf[..n].to_vec(),
                            seq,
                        })),
                    };
                    seq += 1;
                    if !send_ctrl_envelope(&ctrl_tx, env) {
                        break;
                    }
                }

                // Ensure child is reaped cleanly.
                let exit_code = match child.try_wait() {
                    Ok(Some(st)) => st.code().unwrap_or(0),
                    _ => {
                        let _ = child.kill();
                        child.wait().ok().and_then(|s| s.code()).unwrap_or(-1)
                    }
                };
                if !closed.load(Ordering::Acquire) {
                    let close_env = pb::ControlEnvelope {
                        seq: 0,
                        payload: Some(pb::control_envelope::Payload::TermClose(pb::TermClose {
                            term_id,
                            exit_code,
                            reason: "exited".into(),
                        })),
                    };
                    let _ = send_ctrl_envelope(&ctrl_tx, close_env);
                }
            })
            .unwrap_or_else(|e| {
                warn!("failed to spawn PTY reader thread: {e}");
                std::thread::spawn(|| {})
            });
    }
}

// ============================================================================
// Windows ConPTY Backend (Windows 10 1809+)
// ============================================================================

#[cfg(target_os = "windows")]
mod platform_impl {
    use super::*;
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;
    use std::ptr::{null, null_mut};

    type HANDLE = *mut std::ffi::c_void;
    type HPCON = *mut std::ffi::c_void;
    type BOOL = i32;
    type DWORD = u32;
    type HRESULT = i32;

    const INVALID_HANDLE_VALUE: HANDLE = -1isize as HANDLE;
    const EXTENDED_STARTUPINFO_PRESENT: DWORD = 0x0008_0000;
    const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE: usize = 0x0002_0016;

    #[repr(C)]
    #[derive(Copy, Clone)]
    struct COORD {
        x: i16,
        y: i16,
    }

    #[repr(C)]
    struct STARTUPINFOW {
        cb: DWORD,
        lp_reserved: *mut u16,
        lp_desktop: *mut u16,
        lp_title: *mut u16,
        dw_x: DWORD,
        dw_y: DWORD,
        dw_x_size: DWORD,
        dw_y_size: DWORD,
        dw_x_count_chars: DWORD,
        dw_y_count_chars: DWORD,
        dw_fill_attribute: DWORD,
        dw_flags: DWORD,
        w_show_window: u16,
        cb_reserved2: u16,
        lp_reserved2: *mut u8,
        h_std_input: HANDLE,
        h_std_output: HANDLE,
        h_std_error: HANDLE,
    }

    #[repr(C)]
    struct STARTUPINFOEXW {
        startup_info: STARTUPINFOW,
        lp_attribute_list: *mut std::ffi::c_void,
    }

    #[repr(C)]
    struct PROCESS_INFORMATION {
        h_process: HANDLE,
        h_thread: HANDLE,
        dw_process_id: DWORD,
        dw_thread_id: DWORD,
    }

    extern "system" {
        fn CreatePipe(
            h_read_pipe: *mut HANDLE,
            h_write_pipe: *mut HANDLE,
            lp_pipe_attributes: *mut std::ffi::c_void,
            n_size: DWORD,
        ) -> BOOL;
        fn CloseHandle(h_object: HANDLE) -> BOOL;
        fn ReadFile(
            h_file: HANDLE,
            lp_buffer: *mut u8,
            n_number_of_bytes_to_read: DWORD,
            lp_number_of_bytes_read: *mut DWORD,
            lp_overlapped: *mut std::ffi::c_void,
        ) -> BOOL;
        fn WriteFile(
            h_file: HANDLE,
            lp_buffer: *const u8,
            n_number_of_bytes_to_write: DWORD,
            lp_number_of_bytes_written: *mut DWORD,
            lp_overlapped: *mut std::ffi::c_void,
        ) -> BOOL;
        fn CreatePseudoConsole(
            size: COORD,
            h_input: HANDLE,
            h_output: HANDLE,
            dw_flags: DWORD,
            ph_pc: *mut HPCON,
        ) -> HRESULT;
        fn ResizePseudoConsole(h_pc: HPCON, size: COORD) -> HRESULT;
        fn ClosePseudoConsole(h_pc: HPCON);
        fn InitializeProcThreadAttributeList(
            lp_attribute_list: *mut std::ffi::c_void,
            dw_attribute_count: DWORD,
            dw_flags: DWORD,
            lp_size: *mut usize,
        ) -> BOOL;
        fn UpdateProcThreadAttribute(
            lp_attribute_list: *mut std::ffi::c_void,
            dw_flags: DWORD,
            attribute: usize,
            lp_value: *mut std::ffi::c_void,
            cb_size: usize,
            lp_previous_value: *mut std::ffi::c_void,
            lp_return_size: *mut usize,
        ) -> BOOL;
        fn DeleteProcThreadAttributeList(lp_attribute_list: *mut std::ffi::c_void);
        fn CreateProcessW(
            lp_application_name: *const u16,
            lp_command_line: *mut u16,
            lp_process_attributes: *mut std::ffi::c_void,
            lp_thread_attributes: *mut std::ffi::c_void,
            b_inherit_handles: BOOL,
            dw_creation_flags: DWORD,
            lp_environment: *mut std::ffi::c_void,
            lp_current_directory: *const u16,
            lp_startup_info: *mut STARTUPINFOW,
            lp_process_information: *mut PROCESS_INFORMATION,
        ) -> BOOL;
        fn TerminateProcess(h_process: HANDLE, u_exit_code: u32) -> BOOL;
        fn GetExitCodeProcess(h_process: HANDLE, lp_exit_code: *mut DWORD) -> BOOL;
        fn WaitForSingleObject(h_handle: HANDLE, dw_milliseconds: DWORD) -> DWORD;
    }

    struct ConPtyHandles {
        hpcon: HPCON,
        pipe_in_write: HANDLE,
        process: HANDLE,
    }
    unsafe impl Send for ConPtyHandles {}

    pub(super) struct PlatformPty {
        handles: Mutex<Option<ConPtyHandles>>,
        closed: Arc<AtomicBool>,
    }

    fn to_wide(s: &str) -> Vec<u16> {
        OsStr::new(s).encode_wide().chain(std::iter::once(0)).collect()
    }

    fn pick_windows_shell(requested: &str) -> String {
        let req = requested.trim();
        if !req.is_empty() {
            return req.to_string();
        }
        for candidate in ["pwsh.exe", "powershell.exe", "cmd.exe"] {
            if let Ok(paths) = std::env::var("PATH") {
                for dir in paths.split(';') {
                    if std::path::Path::new(dir).join(candidate).exists() {
                        return candidate.to_string();
                    }
                }
            }
        }
        "cmd.exe".to_string()
    }

    impl PlatformPty {
        pub(super) fn spawn(
            term_id: u32,
            cols: u16,
            rows: u16,
            requested_shell: &str,
            cwd: &PathBuf,
            flow: Arc<FlowWindow>,
            ctrl_tx: mpsc::Sender<(Bytes, bool)>,
        ) -> std::result::Result<(Self, String), String> {
            unsafe {
                let mut pipe_in_read: HANDLE = INVALID_HANDLE_VALUE;
                let mut pipe_in_write: HANDLE = INVALID_HANDLE_VALUE;
                let mut pipe_out_read: HANDLE = INVALID_HANDLE_VALUE;
                let mut pipe_out_write: HANDLE = INVALID_HANDLE_VALUE;
                if CreatePipe(&mut pipe_in_read, &mut pipe_in_write, null_mut(), 0) == 0
                    || CreatePipe(&mut pipe_out_read, &mut pipe_out_write, null_mut(), 0) == 0
                {
                    return Err("CreatePipe failed".into());
                }

                let mut hpcon: HPCON = null_mut();
                let hr = CreatePseudoConsole(
                    COORD {
                        x: cols as i16,
                        y: rows as i16,
                    },
                    pipe_in_read,
                    pipe_out_write,
                    0,
                    &mut hpcon,
                );
                CloseHandle(pipe_in_read);
                CloseHandle(pipe_out_write);
                if hr != 0 || hpcon.is_null() {
                    CloseHandle(pipe_in_write);
                    CloseHandle(pipe_out_read);
                    return Err(format!("CreatePseudoConsole failed (HRESULT=0x{hr:08x})"));
                }

                let mut attr_size: usize = 0;
                InitializeProcThreadAttributeList(null_mut(), 1, 0, &mut attr_size);
                let mut attr_buf = vec![0u8; attr_size.max(64)];
                let attr_list = attr_buf.as_mut_ptr() as *mut std::ffi::c_void;
                if InitializeProcThreadAttributeList(attr_list, 1, 0, &mut attr_size) == 0
                    || UpdateProcThreadAttribute(
                        attr_list,
                        0,
                        PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                        hpcon,
                        std::mem::size_of::<HPCON>(),
                        null_mut(),
                        null_mut(),
                    ) == 0
                {
                    ClosePseudoConsole(hpcon);
                    CloseHandle(pipe_in_write);
                    CloseHandle(pipe_out_read);
                    return Err("Failed to initialize ConPTY attribute list".into());
                }

                let mut si: STARTUPINFOEXW = std::mem::zeroed();
                si.startup_info.cb = std::mem::size_of::<STARTUPINFOEXW>() as DWORD;
                si.lp_attribute_list = attr_list;

                let shell = pick_windows_shell(requested_shell);
                let mut cmdline = to_wide(&shell);
                let cwd_wide = to_wide(&cwd.to_string_lossy());
                let mut pi: PROCESS_INFORMATION = std::mem::zeroed();

                let ok = CreateProcessW(
                    null(),
                    cmdline.as_mut_ptr(),
                    null_mut(),
                    null_mut(),
                    0,
                    EXTENDED_STARTUPINFO_PRESENT,
                    null_mut(),
                    cwd_wide.as_ptr(),
                    &mut si.startup_info as *mut STARTUPINFOW,
                    &mut pi,
                );
                DeleteProcThreadAttributeList(attr_list);
                if ok == 0 {
                    ClosePseudoConsole(hpcon);
                    CloseHandle(pipe_in_write);
                    CloseHandle(pipe_out_read);
                    return Err(format!("CreateProcessW failed for '{shell}'"));
                }
                CloseHandle(pi.h_thread);

                let closed = Arc::new(AtomicBool::new(false));
                let closed_reader = Arc::clone(&closed);
                let read_handle_usize = pipe_out_read as usize;
                let proc_handle_usize = pi.h_process as usize;

                std::thread::Builder::new()
                    .name(format!("openuu-conpty-{term_id}"))
                    .spawn(move || {
                        let out_h = read_handle_usize as HANDLE;
                        let proc_h = proc_handle_usize as HANDLE;
                        let mut buf = vec![0u8; TERM_READ_CHUNK];
                        let mut seq: u64 = 1;
                        loop {
                            if closed_reader.load(Ordering::Acquire) {
                                break;
                            }
                            if !flow.consume_or_wait(TERM_READ_CHUNK) {
                                break;
                            }
                            let mut read_bytes: DWORD = 0;
                            let ok = ReadFile(
                                out_h,
                                buf.as_mut_ptr(),
                                buf.len() as DWORD,
                                &mut read_bytes,
                                null_mut(),
                            );
                            if ok == 0 || read_bytes == 0 {
                                break;
                            }
                            let n = read_bytes as usize;
                            if n < TERM_READ_CHUNK {
                                flow.add_credit(TERM_READ_CHUNK - n);
                            }
                            let env = pb::ControlEnvelope {
                                seq: 0,
                                payload: Some(pb::control_envelope::Payload::TermData(
                                    pb::TermData {
                                        term_id,
                                        data: buf[..n].to_vec(),
                                        seq,
                                    },
                                )),
                            };
                            seq += 1;
                            if !send_ctrl_envelope(&ctrl_tx, env) {
                                break;
                            }
                        }
                        CloseHandle(out_h);
                        let mut exit_code: DWORD = 0;
                        WaitForSingleObject(proc_h, 200);
                        GetExitCodeProcess(proc_h, &mut exit_code);
                        if !closed_reader.load(Ordering::Acquire) {
                            let close_env = pb::ControlEnvelope {
                                seq: 0,
                                payload: Some(pb::control_envelope::Payload::TermClose(
                                    pb::TermClose {
                                        term_id,
                                        exit_code: exit_code as i32,
                                        reason: "exited".into(),
                                    },
                                )),
                            };
                            let _ = send_ctrl_envelope(&ctrl_tx, close_env);
                        }
                    })
                    .ok();

                Ok((
                    Self {
                        handles: Mutex::new(Some(ConPtyHandles {
                            hpcon,
                            pipe_in_write,
                            process: pi.h_process,
                        })),
                        closed,
                    },
                    shell,
                ))
            }
        }

        pub(super) fn write(&self, data: &[u8]) -> std::result::Result<(), String> {
            let Ok(guard) = self.handles.lock() else {
                return Err("conpty lock poisoned".into());
            };
            let Some(h) = guard.as_ref() else {
                return Err("conpty closed".into());
            };
            let mut offset = 0;
            while offset < data.len() {
                let mut written: DWORD = 0;
                let ok = unsafe {
                    WriteFile(
                        h.pipe_in_write,
                        data[offset..].as_ptr(),
                        (data.len() - offset) as DWORD,
                        &mut written,
                        null_mut(),
                    )
                };
                if ok == 0 || written == 0 {
                    return Err("WriteFile to ConPTY failed".into());
                }
                offset += written as usize;
            }
            Ok(())
        }

        pub(super) fn resize(&self, cols: u16, rows: u16) -> std::result::Result<(), String> {
            let Ok(guard) = self.handles.lock() else {
                return Ok(());
            };
            if let Some(h) = guard.as_ref() {
                unsafe {
                    ResizePseudoConsole(
                        h.hpcon,
                        COORD {
                            x: cols as i16,
                            y: rows as i16,
                        },
                    );
                }
            }
            Ok(())
        }

        pub(super) fn kill(&self) {
            self.closed.store(true, Ordering::Release);
            if let Ok(mut guard) = self.handles.lock() {
                if let Some(h) = guard.take() {
                    unsafe {
                        ClosePseudoConsole(h.hpcon);
                        CloseHandle(h.pipe_in_write);
                        TerminateProcess(h.process, 1);
                        CloseHandle(h.process);
                    }
                }
            }
        }
    }
}

// ============================================================================
// Unsupported OS Stub (iOS / Android)
// ============================================================================

#[cfg(not(any(target_os = "macos", target_os = "linux", target_os = "windows")))]
mod platform_impl {
    use super::*;

    pub(super) struct PlatformPty;

    impl PlatformPty {
        pub(super) fn spawn(
            _term_id: u32,
            _cols: u16,
            _rows: u16,
            _requested_shell: &str,
            _cwd: &PathBuf,
            _flow: Arc<FlowWindow>,
            _ctrl_tx: mpsc::Sender<(Bytes, bool)>,
        ) -> std::result::Result<(Self, String), String> {
            Err("Remote terminal is not supported on this OS".into())
        }
        pub(super) fn write(&self, _data: &[u8]) -> std::result::Result<(), String> {
            Ok(())
        }
        pub(super) fn resize(&self, _cols: u16, _rows: u16) -> std::result::Result<(), String> {
            Ok(())
        }
        pub(super) fn kill(&self) {}
    }
}

use platform_impl::PlatformPty;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::decode_control_payload;
    use std::time::Duration;

    #[tokio::test]
    async fn pty_disabled_policy_rejects_open() {
        let (tx, _rx) = mpsc::channel(32);
        let mgr = PtyManager::new(false, tx);
        let resp = mgr.open(&pb::TermOpenRequest {
            term_id: 1,
            cols: 80,
            rows: 24,
            shell: String::new(),
            cwd: String::new(),
        });
        assert!(!resp.ok);
        assert!(resp.error.contains("disabled"));
    }

    #[cfg(any(target_os = "macos", target_os = "linux"))]
    #[tokio::test]
    async fn pty_spawns_executes_command_resizes_and_exits() {
        let (tx, mut rx) = mpsc::channel(128);
        let mgr = PtyManager::new(true, tx);
        let resp = mgr.open(&pb::TermOpenRequest {
            term_id: 7,
            cols: 80,
            rows: 24,
            shell: "/bin/sh".into(),
            cwd: std::env::temp_dir().to_string_lossy().to_string(),
        });
        assert!(resp.ok, "pty open failed: {}", resp.error);

        mgr.resize(7, 120, 40);
        mgr.write_input(7, b"echo OPENUU_PTY_OK_12345\nexit 0\n");

        let mut collected = Vec::new();
        let mut saw_close = false;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        while tokio::time::Instant::now() < deadline {
            match tokio::time::timeout(Duration::from_millis(500), rx.recv()).await {
                Ok(Some((framed, _))) => {
                    let env = decode_control_payload(&framed[4..]).unwrap();
                    match env.payload {
                        Some(pb::control_envelope::Payload::TermData(td)) => {
                            assert_eq!(td.term_id, 7);
                            collected.extend_from_slice(&td.data);
                            mgr.add_credit(7, td.data.len() as u32);
                        }
                        Some(pb::control_envelope::Payload::TermClose(tc)) => {
                            assert_eq!(tc.term_id, 7);
                            saw_close = true;
                            break;
                        }
                        _ => {}
                    }
                }
                _ => {
                    if String::from_utf8_lossy(&collected).contains("OPENUU_PTY_OK_12345")
                        && saw_close
                    {
                        break;
                    }
                }
            }
        }
        let text = String::from_utf8_lossy(&collected);
        assert!(
            text.contains("OPENUU_PTY_OK_12345"),
            "expected marker in PTY output, got: {text:?}"
        );
        assert!(saw_close, "expected TermClose when shell exits");
    }
}
