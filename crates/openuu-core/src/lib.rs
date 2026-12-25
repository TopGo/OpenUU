pub mod discovery;
pub mod error;
pub mod ffi;
pub mod fs_service;
pub mod identity;
pub mod local_adb;
pub mod protocol;
pub mod pty_service;
pub mod transport;
#[cfg(feature = "embedded-tsnet")]
pub mod tsnet;
pub mod updater;
pub mod wan;
pub mod webrtc_p2p;

pub use identity::{default_cache_dir, set_global_app_dirs};

#[cfg(any(target_os = "macos", windows, feature = "embedded-tsnet"))]
mod ts_socket;
#[cfg(any(target_os = "macos", windows, target_os = "ios", target_os = "android"))]
mod tailscale;
