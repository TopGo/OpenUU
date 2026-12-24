//! Low-latency H.264 / HEVC Annex-B GStreamer video encoder with automatic hardware
//! probing (VA-API -> NVENC -> x264 / OpenH264 software fallback), dynamic resolution/bitrate
//! adaptation, dirty-frame skipping for X11 BGRx buffers, and direct `pipewiresrc` support
//! for Wayland Portal & GNOME Mutter streams.

use std::collections::HashSet;
use std::os::unix::io::RawFd;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use gstreamer as gst;
use gstreamer::prelude::*;
use gstreamer_app as gst_app;

use crate::models::{
    ClientStreamQualityConfig, StreamNetworkTier, LAN_UNLIMITED, LOCKED_ORIGINAL, VIDEO_CODEC_H264,
    VIDEO_CODEC_HEVC,
    VIDEO_FLAG_KEYFRAME,
};

pub type EncodedFrameCallback = Arc<
    dyn Fn(
            u8,    // codec
            u8,    // flags
            u32,   // window_id
            u64,   // pts_us
            u16,   // reported_width (2x logical points)
            u16,   // reported_height (2x logical points)
            &[u8], // annex_b_data
        ) + Send
        + Sync,
>;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StreamEncodeParams {
    pub enc_w: u32,
    pub enc_h: u32,
    pub reported_w: u16,
    pub reported_h: u16,
    pub fps: u32,
    pub bitrate_kbps: u32,
    pub codec: u8,
}

/// Computes adaptive encoder dimensions, FPS, and bitrate matching OpenUU's wire convention
/// (`reported_w = round(logical_w * 2) & !1`).
#[allow(clippy::too_many_arguments)]
pub fn compute_stream_params(
    logical_w: f32,
    logical_h: f32,
    phys_w: u32,
    phys_h: u32,
    base_fps: u32,
    is_popover: bool,
    dyn_res: bool,
    tier: StreamNetworkTier,
    rtt_ms: u32,
    cong_level: u32,
    q: ClientStreamQualityConfig,
) -> StreamEncodeParams {
    let reported_w = (((logical_w * 2.0).round() as u32).max(2) & !1).min(65534) as u16;
    let reported_h = (((logical_h * 2.0).round() as u32).max(2) & !1).min(65534) as u16;

    let native_w = (if phys_w > 0 { phys_w } else { logical_w.round() as u32 }).max(64) & !1;
    let native_h = (if phys_h > 0 { phys_h } else { logical_h.round() as u32 }).max(64) & !1;

    let mut enc_w = native_w;
    let mut enc_h = native_h;

    let locked = q.mode == LOCKED_ORIGINAL;
    let lan_unlimited = tier != StreamNetworkTier::WanRelay && q.mode == LAN_UNLIMITED;
    if is_popover {
        if enc_w < 128 || enc_h < 128 {
            let scale = (128.0f32 / enc_w as f32).max(128.0f32 / enc_h as f32);
            enc_w = (((enc_w as f32 * scale).ceil() as u32).max(128)) & !1;
            enc_h = (((enc_h as f32 * scale).ceil() as u32).max(128)) & !1;
        }
    } else if !locked && !lan_unlimited {
        let mut target_max_px: f32 = if dyn_res {
            match tier {
                StreamNetworkTier::Lan => 3200.0,
                StreamNetworkTier::WanDirect => {
                    if rtt_ms >= 140 || cong_level >= 2 {
                        1280.0
                    } else if rtt_ms >= 65 || cong_level == 1 {
                        1600.0
                    } else {
                        2560.0
                    }
                }
                StreamNetworkTier::WanRelay => {
                    if rtt_ms >= 260 || cong_level >= 2 {
                        1280.0
                    } else if rtt_ms >= 160 || cong_level == 1 {
                        1600.0
                    } else {
                        1920.0
                    }
                }
            }
        } else {
            match tier {
                StreamNetworkTier::WanRelay => 2560.0,
                _ => 3840.0,
            }
        };

        target_max_px = match q.mode {
            1 | LAN_UNLIMITED => target_max_px.max(if tier == StreamNetworkTier::Lan { 3200.0 } else { 2560.0 }),
            2 => target_max_px.min(1920.0),
            3 => target_max_px.min(1280.0),
            4 => target_max_px.min(960.0),
            _ => {
                if cong_level >= 2 {
                    target_max_px.min(1280.0)
                } else if cong_level == 1 {
                    target_max_px.min(1600.0)
                } else {
                    target_max_px
                }
            }
        };

        if q.max_long_edge > 0 {
            target_max_px = target_max_px.min(q.max_long_edge.max(640) as f32);
        }

        let max_edge = (native_w.max(native_h)).max(1) as f32;
        if max_edge > target_max_px {
            let scale = target_max_px / max_edge;
            enc_w = (((native_w as f32 * scale).round() as u32).max(64)) & !1;
            enc_h = (((native_h as f32 * scale).round() as u32).max(64)) & !1;
        }
    }

    // Locked streams use only source size and the viewer's preset. Other
    // popovers bypass normal dimension selection, but share the relay ceiling.
    if locked || (is_popover && tier == StreamNetworkTier::WanRelay && q.max_long_edge > 0) {
        let edge = enc_w.max(enc_h);
        let limit = if locked {
            if q.max_long_edge == 0 { 2560 } else { q.max_long_edge.clamp(64, 2560) }
        } else {
            q.max_long_edge.max(640)
        };
        if edge > limit {
            let scale = limit as f32 / edge as f32;
            enc_w = ((enc_w as f32 * scale).round() as u32).max(64) & !1;
            enc_h = ((enc_h as f32 * scale).round() as u32).max(64) & !1;
        }
    }

    if lan_unlimited {
        let fps = base_fps.max(120);
        let pixels = (enc_w as u64) * (enc_h as u64);
        let fps_scale = 0.75 + 0.25 * (fps.clamp(60, 240) as f64 / 60.0);
        let mut kbps = (((pixels as f64 * 6.0 * fps_scale) / 1000.0) as u32).clamp(16_000, 80_000);
        if cong_level == 1 {
            kbps = (kbps * 80 / 100).max(12_000);
        } else if cong_level >= 2 {
            kbps = (kbps * 65 / 100).max(12_000);
        }
        let want_hevc = !q.hevc_unsupported
            && !is_popover
            && (q.prefer_hevc || enc_w.max(enc_h) > 4096)
            && has_hevc_encoder();
        let codec = if want_hevc {
            VIDEO_CODEC_HEVC
        } else {
            VIDEO_CODEC_H264
        };
        return StreamEncodeParams {
            enc_w,
            enc_h,
            reported_w,
            reported_h,
            fps,
            bitrate_kbps: kbps,
            codec,
        };
    }

    let mut fps = match tier {
        StreamNetworkTier::Lan => base_fps.clamp(20, 60),
        StreamNetworkTier::WanDirect => {
            base_fps.clamp(20, if rtt_ms >= 95 || cong_level >= 1 { 30 } else { 45 })
        }
        StreamNetworkTier::WanRelay => {
            let relay_cap = if rtt_ms >= 250 || cong_level >= 2 {
                18
            } else if rtt_ms >= 160 || cong_level >= 1 {
                22
            } else if rtt_ms >= 110 {
                26
            } else {
                30
            };
            base_fps.max(15).min(relay_cap)
        }
    };
    fps = match q.mode {
        1 | LOCKED_ORIGINAL | LAN_UNLIMITED => fps.min(60),
        2 => fps.min(45),
        3 => fps.min(30),
        4 => fps.min(24),
        _ => if cong_level >= 2 { fps.min(24) } else { fps },
    };
    if q.max_fps > 0 {
        fps = fps.min(q.max_fps.max(if locked { 1 } else { 15 }));
    }

    let pixels = (enc_w as u64) * (enc_h as u64);
    let fps_factor = 0.25 + 0.75 * (fps.clamp(20, 60) as f64 / 60.0);
    let mut kbps: u32 = match tier {
        StreamNetworkTier::Lan => (((pixels as f64 * 4.2).clamp(6_000_000.0, 16_000_000.0)
            * fps_factor)
            / 1000.0) as u32,
        StreamNetworkTier::WanDirect => (((pixels as f64 * 2.1).clamp(2_400_000.0, 6_500_000.0)
            * fps_factor)
            / 1000.0) as u32,
        StreamNetworkTier::WanRelay => ((pixels as f64 * 2.1).clamp(1_500_000.0, 9_500_000.0)
            / 1000.0) as u32,
    };
    kbps = match q.mode {
        1 | LOCKED_ORIGINAL | LAN_UNLIMITED => {
            let hi_cap_kbps: u32 = match tier {
                StreamNetworkTier::Lan => 16_000,
                StreamNetworkTier::WanDirect => 10_000,
                StreamNetworkTier::WanRelay => 9_500,
            };
            let bpp = if tier == StreamNetworkTier::Lan { 4.2 } else { 2.3 };
            let hi_target = ((pixels as f64 * bpp * fps_factor) / 1000.0) as u32;
            kbps.max(hi_target).min(hi_cap_kbps)
        }
        2 => kbps.min((((pixels as f64 * 1.85 * fps_factor) / 1000.0) as u32).clamp(1_200, 3_600)),
        3 => kbps.min((((pixels as f64 * 1.25 * fps_factor) / 1000.0) as u32).clamp(750, 1_750)),
        4 => kbps.min((((pixels as f64 * 0.90 * fps_factor) / 1000.0) as u32).clamp(450, 920)),
        _ => {
            if tier == StreamNetworkTier::WanRelay {
                if rtt_ms >= 260 {
                    kbps.min(1_200)
                } else if rtt_ms >= 180 {
                    kbps.min(2_500)
                } else if rtt_ms >= 120 {
                    kbps.min(5_000)
                } else {
                    kbps.min(9_500)
                }
            } else if rtt_ms >= 160 {
                kbps.min(1_800)
            } else {
                kbps
            }
        }
    };
    if cong_level >= 2 {
        kbps = (kbps * 55 / 100).max(700);
    } else if cong_level == 1 {
        kbps = (kbps * 75 / 100).max(900);
    }
    kbps = kbps.max(600);
    if q.max_bitrate_kbps > 0 {
        // Apply the ceiling last so a 500 kbit/s relay tier survives the normal floor.
        let floor = if locked {
            1
        } else if tier == StreamNetworkTier::WanRelay {
            350
        } else {
            600
        };
        kbps = kbps.min(q.max_bitrate_kbps.max(floor));
    }
    if locked && tier != StreamNetworkTier::Lan {
        // Reserve 0.08 bits per pixel per frame. Reduce cadence before size.
        fps = fps.min((kbps as u64 * 12_500 / pixels).max(1) as u32);
    }

    let want_hevc = !q.hevc_unsupported
        && !is_popover
        && (q.prefer_hevc || matches!(q.mode, 3 | 4))
        && has_hevc_encoder();
    let codec = if want_hevc {
        VIDEO_CODEC_HEVC
    } else {
        VIDEO_CODEC_H264
    };

    StreamEncodeParams {
        enc_w,
        enc_h,
        reported_w,
        reported_h,
        fps,
        bitrate_kbps: kbps,
        codec,
    }
}

static FAILED_ENCODERS: OnceLock<Mutex<HashSet<&'static str>>> = OnceLock::new();

fn failed_encoders() -> &'static Mutex<HashSet<&'static str>> {
    FAILED_ENCODERS.get_or_init(|| Mutex::new(HashSet::new()))
}

fn is_encoder_failed(name: &str) -> bool {
    failed_encoders()
        .lock()
        .map(|s| s.contains(name))
        .unwrap_or(false)
}

pub(crate) fn mark_encoder_failed(name: &'static str) {
    if let Ok(mut s) = failed_encoders().lock() {
        s.insert(name);
    }
}

fn reset_failed_encoders() {
    if let Ok(mut s) = failed_encoders().lock() {
        s.clear();
    }
}

#[derive(Debug, Clone)]
pub(crate) struct EncoderCandidate {
    pub name: &'static str,
    pub codec: u8,
    /// Pixel format expected by the encoder sink pad (`NV12` for VA-API/NVENC, `I420` for x264/OpenH264).
    pub input_format: &'static str,
    pub stage: String,
}

fn has_hevc_encoder() -> bool {
    let _ = gst::init();
    if gst::ElementFactory::find("h265parse").is_none() {
        return false;
    }
    ["vah265lpenc", "vah265enc", "nvh265enc"]
        .iter()
        .any(|&name| !is_encoder_failed(name) && gst::ElementFactory::find(name).is_some())
}

pub(crate) fn build_encoder_candidates(
    codec: u8,
    bitrate_kbps: u32,
    _fps: u32,
) -> Result<Vec<EncoderCandidate>, String> {
    let _ = gst::init();
    // Use ultra-long GOPs within each GStreamer plugin's valid ParamSpec range so encoders never
    // blow bitrate every 2 seconds on periodic IDRs; keyframes are triggered on demand via UpstreamForceKeyUnit.
    const VA_MAX_GOP: u32 = 1024; // GstVa key-int-max ParamSpec ceiling
    const SW_MAX_GOP: u32 = 36_000;
    let bps = bitrate_kbps * 1000;
    let has_h265parse = gst::ElementFactory::find("h265parse").is_some();
    let has_h264parse = gst::ElementFactory::find("h264parse").is_some();

    let mut all = Vec::new();

    if codec == VIDEO_CODEC_HEVC && has_h265parse {
        if gst::ElementFactory::find("vah265lpenc").is_some() {
            all.push(EncoderCandidate {
                name: "vah265lpenc",
                codec: VIDEO_CODEC_HEVC,
                input_format: "NV12",
                stage: format!(
                    "vah265lpenc name=codec bitrate={bitrate_kbps} key-int-max={VA_MAX_GOP} target-usage=7 ! \
                     h265parse config-interval=-1 ! video/x-h265,stream-format=byte-stream,alignment=au"
                ),
            });
        }
        if gst::ElementFactory::find("vah265enc").is_some() {
            all.push(EncoderCandidate {
                name: "vah265enc",
                codec: VIDEO_CODEC_HEVC,
                input_format: "NV12",
                stage: format!(
                    "vah265enc name=codec bitrate={bitrate_kbps} key-int-max={VA_MAX_GOP} target-usage=7 ! \
                     h265parse config-interval=-1 ! video/x-h265,stream-format=byte-stream,alignment=au"
                ),
            });
        }
        if gst::ElementFactory::find("nvh265enc").is_some() {
            all.push(EncoderCandidate {
                name: "nvh265enc",
                codec: VIDEO_CODEC_HEVC,
                input_format: "NV12",
                stage: format!(
                    "nvh265enc name=codec bitrate={bitrate_kbps} gop-size=-1 preset=low-latency-hq zerolatency=true ! \
                     h265parse config-interval=-1 ! video/x-h265,stream-format=byte-stream,alignment=au"
                ),
            });
        }
    }

    // H.264 hardware -> software cascade
    if has_h264parse && gst::ElementFactory::find("vah264lpenc").is_some() {
        all.push(EncoderCandidate {
            name: "vah264lpenc",
            codec: VIDEO_CODEC_H264,
            input_format: "NV12",
            stage: format!(
                "vah264lpenc name=codec bitrate={bitrate_kbps} key-int-max={VA_MAX_GOP} target-usage=7 ! \
                 h264parse config-interval=-1 ! video/x-h264,stream-format=byte-stream,alignment=au"
            ),
        });
    }
    if has_h264parse && gst::ElementFactory::find("vah264enc").is_some() {
        all.push(EncoderCandidate {
            name: "vah264enc",
            codec: VIDEO_CODEC_H264,
            input_format: "NV12",
            stage: format!(
                "vah264enc name=codec bitrate={bitrate_kbps} key-int-max={VA_MAX_GOP} target-usage=7 ! \
                 h264parse config-interval=-1 ! video/x-h264,stream-format=byte-stream,alignment=au"
            ),
        });
    }
    if has_h264parse && gst::ElementFactory::find("nvh264enc").is_some() {
        all.push(EncoderCandidate {
            name: "nvh264enc",
            codec: VIDEO_CODEC_H264,
            input_format: "NV12",
            stage: format!(
                "nvh264enc name=codec bitrate={bitrate_kbps} gop-size=-1 preset=low-latency-hq zerolatency=true ! \
                 h264parse config-interval=-1 ! video/x-h264,stream-format=byte-stream,alignment=au"
            ),
        });
    }
    if gst::ElementFactory::find("x264enc").is_some() {
        let stage = if has_h264parse {
            format!(
                "x264enc name=codec bitrate={bitrate_kbps} key-int-max={SW_MAX_GOP} \
                 tune=zerolatency sliced-threads=false speed-preset=ultrafast bframes=0 threads=2 aud=true ! \
                 video/x-h264,profile=constrained-baseline ! \
                 h264parse config-interval=-1 ! video/x-h264,stream-format=byte-stream,alignment=au"
            )
        } else {
            format!(
                "x264enc name=codec bitrate={bitrate_kbps} key-int-max={SW_MAX_GOP} \
                 tune=zerolatency sliced-threads=false speed-preset=ultrafast bframes=0 threads=2 aud=true byte-stream=true ! \
                 video/x-h264,stream-format=byte-stream,profile=constrained-baseline"
            )
        };
        all.push(EncoderCandidate {
            name: "x264enc",
            codec: VIDEO_CODEC_H264,
            input_format: "I420",
            stage,
        });
    }
    if has_h264parse && gst::ElementFactory::find("openh264enc").is_some() {
        all.push(EncoderCandidate {
            name: "openh264enc",
            codec: VIDEO_CODEC_H264,
            input_format: "I420",
            stage: format!(
                "openh264enc name=codec bitrate={bps} gop-size=300 complexity=low rate-control=bitrate ! \
                 video/x-h264,profile=constrained-baseline ! \
                 h264parse config-interval=-1 ! video/x-h264,stream-format=byte-stream,alignment=au"
            ),
        });
    }
    if has_h264parse && gst::ElementFactory::find("avenc_h264").is_some() {
        all.push(EncoderCandidate {
            name: "avenc_h264",
            codec: VIDEO_CODEC_H264,
            input_format: "I420",
            stage: format!(
                "avenc_h264 name=codec bitrate={bps} ! \
                 h264parse config-interval=-1 ! video/x-h264,stream-format=byte-stream,alignment=au"
            ),
        });
    }

    if all.is_empty() {
        return Err(
            "No H.264/HEVC GStreamer encoder plugin found (install gstreamer1.0-plugins-bad / ugly)"
                .to_string(),
        );
    }

    let filtered: Vec<EncoderCandidate> = all
        .iter()
        .filter(|c| !is_encoder_failed(c.name))
        .cloned()
        .collect();
    if filtered.is_empty() {
        // Every installed candidate previously failed; allow a fresh pass on the next retry window.
        reset_failed_encoders();
        Ok(all)
    } else {
        Ok(filtered)
    }
}

pub(crate) fn pop_pipeline_bus_error(pipeline: &gst::Pipeline) -> Option<String> {
    let bus = pipeline.bus()?;
    while let Some(msg) = bus.pop_filtered(&[gst::MessageType::Error]) {
        if let gst::MessageView::Error(err) = msg.view() {
            let src = err
                .src()
                .map(|s| s.path_string().to_string())
                .unwrap_or_else(|| "pipeline".to_string());
            let debug = err.debug().map(|d| format!(" ({d})")).unwrap_or_default();
            return Some(format!("{src}: {}{debug}", err.error()));
        }
    }
    None
}

/// Checks Annex-B byte-stream NALU headers to detect IDR/CRA keyframes reliably across
/// hardware & software encoders (in addition to `BufferFlags::DELTA_UNIT`).
pub fn is_annexb_keyframe(codec: u8, data: &[u8]) -> bool {
    let mut i = 0usize;
    while i + 4 < data.len() {
        let sc_len = if data[i] == 0 && data[i + 1] == 0 && data[i + 2] == 1 {
            3
        } else if i + 5 < data.len()
            && data[i] == 0
            && data[i + 1] == 0
            && data[i + 2] == 0
            && data[i + 3] == 1
        {
            4
        } else {
            i += 1;
            continue;
        };
        let hdr = data[i + sc_len];
        if codec == VIDEO_CODEC_HEVC {
            let nal_type = (hdr >> 1) & 0x3F;
            // IDR_W_RADL(19), IDR_N_LP(20), CRA_NUT(21)
            if (19..=21).contains(&nal_type) {
                return true;
            }
        } else {
            let nal_type = hdr & 0x1F;
            // H.264 IDR slice = 5
            if nal_type == 5 {
                return true;
            }
        }
        i += sc_len + 1;
    }
    false
}

fn now_us() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_micros() as u64)
        .unwrap_or(0)
}

const MAX_IDLE_REFINE_PASSES: u8 = 6;
const IDLE_REFINE_START: Duration = Duration::from_millis(180);
const IDLE_REFINE_DONE_BYTES: usize = 512;
const INITIAL_WARMUP_BURST_FRAMES: u8 = 8;
const KEYFRAME_FOLLOWUP_BURST_FRAMES: u8 = 6;
const IDLE_KEEPALIVE_INTERVAL: Duration = Duration::from_millis(450);

/// Pure decision helper for X11 post-motion multi-pass residual refinement.
fn should_run_idle_refine(
    refine_remaining: &mut u8,
    last_encoded_bytes: usize,
    since_motion: Duration,
    since_push: Duration,
    fps: u32,
) -> bool {
    if *refine_remaining == 0 {
        return false;
    }
    if last_encoded_bytes < IDLE_REFINE_DONE_BYTES {
        *refine_remaining = 0;
        return false;
    }
    let min_step = Duration::from_millis((1000 / fps.max(1)).max(40) as u64);
    if since_motion < IDLE_REFINE_START || since_push < min_step {
        return false;
    }
    *refine_remaining -= 1;
    true
}

/// Raw BGRx frame encoder used by X11 full-screen and `XComposite` single-window capture.
pub struct BgraVideoEncoder {
    pipeline: gst::Pipeline,
    appsrc: gst_app::AppSrc,
    params: StreamEncodeParams,
    actual_codec: u8,
    encoder_name: &'static str,
    start_instant: Instant,
    last_frame: Vec<u8>,
    frames_pushed: u64,
    last_motion_at: Instant,
    last_push_at: Instant,
    refine_remaining: u8,
    burst_remaining: u8,
    last_encoded_bytes: Arc<AtomicUsize>,
}

impl BgraVideoEncoder {
    pub fn new(
        window_id: u32,
        src_w: u32,
        src_h: u32,
        params: StreamEncodeParams,
        on_encoded: EncodedFrameCallback,
    ) -> Result<Self, String> {
        let _ = gst::init();
        let candidates = build_encoder_candidates(params.codec, params.bitrate_kbps, params.fps)?;

        let scale_stage = if src_w != params.enc_w || src_h != params.enc_h {
            format!(
                "videoscale ! video/x-raw,width={},height={} ! ",
                params.enc_w, params.enc_h
            )
        } else {
            String::new()
        };

        let mut last_err = String::from("no encoder candidate succeeded");
        for cand in candidates {
            let desc = format!(
                "appsrc name=src is-live=true format=time do-timestamp=true \
                 caps=\"video/x-raw,format=BGRx,width={src_w},height={src_h},framerate={}/1\" ! \
                 {scale_stage}videoconvert ! video/x-raw,format={} ! \
                 {} ! appsink name=sink sync=false max-buffers=4 drop=true emit-signals=true",
                params.fps, cand.input_format, cand.stage
            );

            let elem = match gst::parse::launch(&desc) {
                Ok(e) => e,
                Err(e) => {
                    last_err = format!("{} launch failed: {e}", cand.name);
                    tracing::warn!("Linux video encoder '{}' failed ({last_err}); trying fallback", cand.name);
                    mark_encoder_failed(cand.name);
                    continue;
                }
            };
            let pipeline = match elem.dynamic_cast::<gst::Pipeline>() {
                Ok(p) => p,
                Err(e) => {
                    let _ = e.set_state(gst::State::Null);
                    last_err = format!("{} pipeline cast failed", cand.name);
                    mark_encoder_failed(cand.name);
                    continue;
                }
            };
            let Some(appsrc) = pipeline
                .by_name("src")
                .and_then(|e| e.dynamic_cast::<gst_app::AppSrc>().ok())
            else {
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} missing encoder appsrc", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            };
            let Some(appsink) = pipeline
                .by_name("sink")
                .and_then(|e| e.dynamic_cast::<gst_app::AppSink>().ok())
            else {
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} missing encoder appsink", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            };

            let actual_codec = cand.codec;
            let rep_w = params.reported_w;
            let rep_h = params.reported_h;
            let last_encoded_bytes = Arc::new(AtomicUsize::new(usize::MAX));
            let encoded_bytes_cb = last_encoded_bytes.clone();
            let on_encoded_cb = on_encoded.clone();

            appsink.set_callbacks(
                gst_app::AppSinkCallbacks::builder()
                    .new_sample(move |sink| {
                        let sample = sink.pull_sample().map_err(|_| gst::FlowError::Eos)?;
                        let buffer = sample.buffer().ok_or(gst::FlowError::Error)?;
                        let is_delta = buffer.flags().contains(gst::BufferFlags::DELTA_UNIT);
                        let map = buffer.map_readable().map_err(|_| gst::FlowError::Error)?;
                        let data = map.as_slice();
                        if !data.is_empty() {
                            let kf = !is_delta || is_annexb_keyframe(actual_codec, data);
                            encoded_bytes_cb.store(
                                if kf { usize::MAX } else { data.len() },
                                Ordering::Relaxed,
                            );
                            let flags = if kf { VIDEO_FLAG_KEYFRAME } else { 0 };
                            on_encoded_cb(actual_codec, flags, window_id, now_us(), rep_w, rep_h, data);
                        }
                        Ok(gst::FlowSuccess::Ok)
                    })
                    .build(),
            );

            if let Err(e) = pipeline.set_state(gst::State::Playing) {
                let bus_err = pop_pipeline_bus_error(&pipeline)
                    .map(|b| format!("; bus: {b}"))
                    .unwrap_or_default();
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} failed to start: {e}{bus_err}", cand.name);
                tracing::warn!("Linux video encoder '{}' failed ({last_err}); trying fallback", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            }

            if let Some(bus_err) = pop_pipeline_bus_error(&pipeline) {
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} bus error: {bus_err}", cand.name);
                tracing::warn!("Linux video encoder '{}' failed ({last_err}); trying fallback", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            }

            tracing::info!(
                "Linux X11 video encoder started: {} (format={}, codec={}, {}x{} -> {}x{} @ {}fps, {}kbps)",
                cand.name,
                cand.input_format,
                actual_codec,
                src_w,
                src_h,
                params.enc_w,
                params.enc_h,
                params.fps,
                params.bitrate_kbps
            );

            let now = Instant::now();
            return Ok(Self {
                pipeline,
                appsrc,
                params,
                actual_codec,
                encoder_name: cand.name,
                start_instant: now,
                last_frame: Vec::new(),
                frames_pushed: 0,
                last_motion_at: now,
                last_push_at: now,
                refine_remaining: MAX_IDLE_REFINE_PASSES,
                burst_remaining: INITIAL_WARMUP_BURST_FRAMES,
                last_encoded_bytes,
            });
        }

        Err(last_err)
    }

    pub fn params(&self) -> StreamEncodeParams {
        self.params
    }

    /// Keep the encoder and its references when only its live bitrate changed.
    pub fn apply_params(&mut self, next: StreamEncodeParams) -> bool {
        if self.params == next {
            return true;
        }
        if (StreamEncodeParams {
            bitrate_kbps: next.bitrate_kbps,
            ..self.params
        }) != next
            || !set_live_bitrate(&self.pipeline, next.bitrate_kbps)
        {
            return false;
        }
        self.params = next;
        true
    }

    pub fn actual_codec(&self) -> u8 {
        self.actual_codec
    }

    pub fn request_keyframe(&self) {
        let ev = gstreamer_video::UpstreamForceKeyUnitEvent::builder()
            .all_headers(true)
            .build();
        // Upstream requests must travel from the sink through the encoder.
        let _ = self.pipeline.send_event(ev);
    }

    /// Pushes a BGRx frame (`src_w * src_h * 4` bytes). Automatically skips identical idle frames
    /// after running initial/keyframe warmup bursts and up to 6 post-motion residual refinement passes
    /// (plus a <1 kbps P-skip keepalive every 450 ms so hardware/software decoders never stall on static screens).
    pub fn push_bgrx_frame(&mut self, bgrx: &[u8], force_push: bool) -> Result<bool, String> {
        let now = Instant::now();
        let is_same = self.frames_pushed > 0 && bgrx_frames_equal(&self.last_frame, bgrx);
        if force_push {
            self.burst_remaining = self.burst_remaining.max(KEYFRAME_FOLLOWUP_BURST_FRAMES);
        }
        if !force_push && self.burst_remaining == 0 && self.frames_pushed > 3 && is_same {
            let since_push = now.saturating_duration_since(self.last_push_at);
            let last_bytes = self.last_encoded_bytes.load(Ordering::Relaxed);
            let keepalive_due = since_push >= IDLE_KEEPALIVE_INTERVAL;
            if !keepalive_due
                && !should_run_idle_refine(
                    &mut self.refine_remaining,
                    last_bytes,
                    now.saturating_duration_since(self.last_motion_at),
                    since_push,
                    self.params.fps,
                )
            {
                return Ok(false);
            }
        } else if !is_same || self.frames_pushed == 0 {
            self.last_frame.resize(bgrx.len(), 0);
            self.last_frame.copy_from_slice(bgrx);
            self.last_motion_at = now;
            self.refine_remaining = MAX_IDLE_REFINE_PASSES;
            self.last_encoded_bytes.store(usize::MAX, Ordering::Relaxed);
        }
        self.burst_remaining = self.burst_remaining.saturating_sub(1);

        if force_push {
            self.request_keyframe();
        }

        let mut buf = gst::Buffer::with_size(bgrx.len()).map_err(|e| e.to_string())?;
        {
            let buf_ref = buf.get_mut().ok_or_else(|| "buffer mut failed".to_string())?;
            let pts_ns = self.start_instant.elapsed().as_nanos() as u64;
            buf_ref.set_pts(gst::ClockTime::from_nseconds(pts_ns));
            let mut map = buf_ref.map_writable().map_err(|e| e.to_string())?;
            map.as_mut_slice().copy_from_slice(bgrx);
        }

        if let Err(e) = self.appsrc.push_buffer(buf) {
            let bus_detail = pop_pipeline_bus_error(&self.pipeline)
                .map(|b| format!(" ({b})"))
                .unwrap_or_default();
            if self.frames_pushed < 5
                || matches!(e, gst::FlowError::NotNegotiated | gst::FlowError::Error)
            {
                mark_encoder_failed(self.encoder_name);
            }
            return Err(format!(
                "appsrc push failed on {}: {e}{bus_detail}",
                self.encoder_name
            ));
        }
        self.last_push_at = now;
        self.frames_pushed += 1;
        Ok(true)
    }
}

impl Drop for BgraVideoEncoder {
    fn drop(&mut self) {
        let _ = self.pipeline.set_state(gst::State::Null);
    }
}

fn set_live_bitrate(pipeline: &gst::Pipeline, kbps: u32) -> bool {
    let Some(enc) = pipeline.by_name("codec") else {
        return false;
    };
    let Some(prop) = enc.find_property("bitrate") else {
        return false;
    };
    if !prop.flags().contains(gst::PARAM_FLAG_MUTABLE_PLAYING)
        || prop.value_type() != u32::static_type()
    {
        return false;
    }
    // OpenH264 expects bits per second. x264, VA and NVENC use kbit/s.
    let bps = enc.factory().is_some_and(|f| f.name() == "openh264enc");
    enc.set_property("bitrate", if bps { kbps * 1000 } else { kbps });
    true
}

/// Retain the PipeWire source, portal fd and logical coordinates across link changes.
/// Only the worker updates this state. The appsink callback never takes this mutex.
pub(crate) fn apply_pipewire_params(
    pipeline: &gst::Pipeline,
    previous: &Mutex<StreamEncodeParams>,
    input_format: &str,
    params: StreamEncodeParams,
) {
    let mut old = previous.lock().expect("PipeWire encoder parameters");
    if *old == params {
        return;
    }
    if old.bitrate_kbps != params.bitrate_kbps && !set_live_bitrate(pipeline, params.bitrate_kbps) {
        tracing::warn!("PipeWire encoder does not support live bitrate changes");
    }
    if old.fps != params.fps {
        if let Some(rate) = pipeline.by_name("pace") {
            rate.set_property("max-rate", params.fps as i32);
        }
    }
    if (old.enc_w, old.enc_h) != (params.enc_w, params.enc_h) {
        if let Some(filter) = pipeline.by_name("scaled") {
            let caps = gst::Caps::builder("video/x-raw")
                .field("format", input_format)
                .field("width", params.enc_w as i32)
                .field("height", params.enc_h as i32)
                .build();
            filter.set_property("caps", caps);
        }
    }
    *old = params;
}

/// Direct PipeWire stream encoder used for Wayland `xdg-desktop-portal` and Ubuntu 26.04
/// GNOME Mutter `RecordWindow` streams.
pub struct PipeWireVideoEncoder {
    pipeline: gst::Pipeline,
    input_format: &'static str,
    params: Mutex<StreamEncodeParams>,
    stopped: Arc<AtomicBool>,
}

impl PipeWireVideoEncoder {
    pub fn new(
        window_id: u32,
        pipewire_node_id: u32,
        pipewire_fd: Option<RawFd>,
        params: StreamEncodeParams,
        on_encoded: EncodedFrameCallback,
    ) -> Result<Self, String> {
        let _ = gst::init();
        let candidates = build_encoder_candidates(params.codec, params.bitrate_kbps, params.fps)?;

        let fd_prop = match pipewire_fd {
            Some(fd) if fd >= 0 => format!("fd={fd} "),
            _ => String::new(),
        };

        let mut last_err = String::from("no PipeWire encoder candidate succeeded");
        for cand in candidates {
            let desc = format!(
                "pipewiresrc name=pwsrc {fd_prop}path={pipewire_node_id} do-timestamp=true keepalive-time=1000 ! \
                 videorate name=pace drop-only=true max-rate={} ! \
                 videoscale ! videoconvert ! \
                 capsfilter name=scaled caps=\"video/x-raw,format={},width={},height={}\" ! \
                 {} ! appsink name=sink sync=false max-buffers=4 drop=true emit-signals=true",
                params.fps, cand.input_format, params.enc_w, params.enc_h, cand.stage
            );

            let elem = match gst::parse::launch(&desc) {
                Ok(e) => e,
                Err(e) => {
                    last_err = format!("{} pipewiresrc launch failed: {e}", cand.name);
                    tracing::warn!("PipeWire video encoder '{}' failed ({last_err}); trying fallback", cand.name);
                    mark_encoder_failed(cand.name);
                    continue;
                }
            };
            let pipeline = match elem.dynamic_cast::<gst::Pipeline>() {
                Ok(p) => p,
                Err(e) => {
                    let _ = e.set_state(gst::State::Null);
                    last_err = format!("{} pipewire pipeline cast failed", cand.name);
                    mark_encoder_failed(cand.name);
                    continue;
                }
            };
            let Some(appsink) = pipeline
                .by_name("sink")
                .and_then(|e| e.dynamic_cast::<gst_app::AppSink>().ok())
            else {
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} missing appsink", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            };

            let stopped = Arc::new(AtomicBool::new(false));
            let stop_cb = stopped.clone();
            let actual_codec = cand.codec;
            let rep_w = params.reported_w;
            let rep_h = params.reported_h;
            let on_encoded_cb = on_encoded.clone();

            appsink.set_callbacks(
                gst_app::AppSinkCallbacks::builder()
                    .new_sample(move |sink| {
                        if stop_cb.load(Ordering::Relaxed) {
                            return Err(gst::FlowError::Eos);
                        }
                        let sample = sink.pull_sample().map_err(|_| gst::FlowError::Eos)?;
                        let buffer = sample.buffer().ok_or(gst::FlowError::Error)?;
                        let is_delta = buffer.flags().contains(gst::BufferFlags::DELTA_UNIT);
                        let map = buffer.map_readable().map_err(|_| gst::FlowError::Error)?;
                        let data = map.as_slice();
                        if !data.is_empty() {
                            let kf = !is_delta || is_annexb_keyframe(actual_codec, data);
                            let flags = if kf { VIDEO_FLAG_KEYFRAME } else { 0 };
                            on_encoded_cb(actual_codec, flags, window_id, now_us(), rep_w, rep_h, data);
                        }
                        Ok(gst::FlowSuccess::Ok)
                    })
                    .build(),
            );

            if let Err(e) = pipeline.set_state(gst::State::Playing) {
                let bus_err = pop_pipeline_bus_error(&pipeline)
                    .map(|b| format!("; bus: {b}"))
                    .unwrap_or_default();
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} failed to start PipeWire encoder pipeline: {e}{bus_err}", cand.name);
                tracing::warn!("PipeWire video encoder '{}' failed ({last_err}); trying fallback", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            }

            if let Some(bus_err) = pop_pipeline_bus_error(&pipeline) {
                let _ = pipeline.set_state(gst::State::Null);
                last_err = format!("{} PipeWire bus error: {bus_err}", cand.name);
                tracing::warn!("PipeWire video encoder '{}' failed ({last_err}); trying fallback", cand.name);
                mark_encoder_failed(cand.name);
                continue;
            }

            tracing::info!(
                "Linux PipeWire video encoder started: {} (format={}, codec={}, {}x{} @ {}fps, {}kbps)",
                cand.name,
                cand.input_format,
                actual_codec,
                params.enc_w,
                params.enc_h,
                params.fps,
                params.bitrate_kbps
            );

            return Ok(Self {
                pipeline,
                input_format: cand.input_format,
                stopped,
                params: Mutex::new(params),
            });
        }

        Err(last_err)
    }

    pub fn apply_params(&self, next: StreamEncodeParams) {
        apply_pipewire_params(&self.pipeline, &self.params, self.input_format, next);
    }

    pub fn request_keyframe(&self) {
        let ev = gstreamer_video::UpstreamForceKeyUnitEvent::builder()
            .all_headers(true)
            .build();
        let _ = self.pipeline.send_event(ev);
    }
}

impl Drop for PipeWireVideoEncoder {
    fn drop(&mut self) {
        self.stopped.store(true, Ordering::Relaxed);
        let _ = self.pipeline.set_state(gst::State::Null);
    }
}

/// Exact full-frame BGRx equality check ignoring the X/alpha padding byte (byte 3 of each pixel).
/// Compares 2 pixels (`u64`) per iteration so even a 1-pixel UI update (button hover/click,
/// caret blink, checkbox) is never dropped as unchanged.
fn bgrx_frames_equal(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    const MASK_2PX: u64 = 0x00FF_FFFF_00FF_FFFF;
    let mut a_chunks = a.chunks_exact(8);
    let mut b_chunks = b.chunks_exact(8);
    for (ac, bc) in a_chunks.by_ref().zip(b_chunks.by_ref()) {
        let av = u64::from_le_bytes(ac.try_into().unwrap()) & MASK_2PX;
        let bv = u64::from_le_bytes(bc.try_into().unwrap()) & MASK_2PX;
        if av != bv {
            return false;
        }
    }
    let a_rem = a_chunks.remainder();
    let b_rem = b_chunks.remainder();
    let mut i = 0;
    while i + 3 < a_rem.len() {
        if a_rem[i] != b_rem[i] || a_rem[i + 1] != b_rem[i + 1] || a_rem[i + 2] != b_rem[i + 2] {
            return false;
        }
        i += 4;
    }
    a_rem[i..] == b_rem[i..]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bgrx_frames_equal_detects_single_pixel_change_and_ignores_alpha() {
        let a = vec![0x20u8; 64 * 32 * 4];
        let mut b = a.clone();
        // Differing X/alpha padding bytes alone must still compare equal.
        b[3] = 0xFF;
        b[127] = 0x00;
        assert!(bgrx_frames_equal(&a, &b));

        // Flip a single RGB byte at an odd pixel offset that a sparse strided hash would skip.
        let px_off = (17 * 64 + 29) * 4;
        b[px_off + 1] ^= 0x01;
        assert!(!bgrx_frames_equal(&a, &b));

        // Tail pixel (odd pixel count, testing remainder path).
        let tail_a = vec![10u8; 12];
        let mut tail_b = tail_a.clone();
        tail_b[11] = 0xFF;
        assert!(bgrx_frames_equal(&tail_a, &tail_b));
        tail_b[8] = 11;
        assert!(!bgrx_frames_equal(&tail_a, &tail_b));
    }

    #[test]
    fn locked_original_keeps_dimensions_as_budget_and_path_change() {
        use crate::models::RelayBudget;
        let q = ClientStreamQualityConfig::preset(LOCKED_ORIGINAL);
        assert_eq!((q.max_long_edge, q.max_fps, q.max_bitrate_kbps), (2560, 60, 8500));
        let budget = RelayBudget { max_long_edge: 480, max_fps: 6, max_bitrate_kbps: 100 };
        let constrained = budget.limit(q);
        for tier in [StreamNetworkTier::WanRelay, StreamNetworkTier::WanDirect] {
            for dynamic in [false, true] {
                let stream = |w, h, cfg| {
                    compute_stream_params(1920., 1080., w, h, 60, false, dynamic, tier, 410, 3, cfg)
                };
                let slow = stream(3840, 2160, constrained);
                let fast = stream(3840, 2160, q);
                assert_eq!((slow.enc_w, slow.enc_h), (2560, 1440));
                assert_eq!((fast.enc_w, fast.enc_h), (slow.enc_w, slow.enc_h));
                assert_eq!((slow.fps, slow.bitrate_kbps), (1, 100));
                assert!(fast.fps > slow.fps && fast.bitrate_kbps <= 8500);
                let small = stream(800, 600, constrained);
                assert_eq!((small.enc_w, small.enc_h), (800, 600));
                let limited = stream(1920, 1080, ClientStreamQualityConfig {
                    max_long_edge: 1280, max_fps: 3, ..q
                });
                assert_eq!((limited.enc_w, limited.enc_h, limited.fps), (1280, 720, 3));
            }
        }
        let lan = compute_stream_params(1920., 1080., 3840, 2160, 60, false, true,
            StreamNetworkTier::Lan, 0, 0, q);
        assert_eq!((lan.enc_w, lan.enc_h, lan.fps), (2560, 1440, 60));
        assert_eq!(budget.limit(ClientStreamQualityConfig::preset(1)).max_long_edge, 480);

        // Multi-pass idle residual refinement helper
        let mut rem = MAX_IDLE_REFINE_PASSES;
        assert!(!should_run_idle_refine(
            &mut rem,
            4096,
            Duration::from_millis(120),
            Duration::from_millis(50),
            60
        ));
        assert_eq!(rem, 6);
        assert!(should_run_idle_refine(
            &mut rem,
            4096,
            Duration::from_millis(200),
            Duration::from_millis(45),
            60
        ));
        assert_eq!(rem, 5);
        // Converged delta (< 512 B) zeroes remaining passes immediately
        assert!(!should_run_idle_refine(
            &mut rem,
            240,
            Duration::from_millis(260),
            Duration::from_millis(45),
            60
        ));
        assert_eq!(rem, 0);
    }

    #[test]
    fn encoder_candidates_use_compatible_pixel_formats_and_skip_failed() {
        reset_failed_encoders();
        let candidates = match build_encoder_candidates(VIDEO_CODEC_H264, 2000, 30) {
            Ok(c) => c,
            Err(_) => return, // Skip gracefully on hosts with no GStreamer H.264 plugins
        };
        assert!(!candidates.is_empty());
        for c in &candidates {
            if c.name.starts_with("va") || c.name.starts_with("nv") {
                assert_eq!(c.input_format, "NV12", "HW encoder {} must receive NV12", c.name);
            } else {
                assert_eq!(c.input_format, "I420", "SW encoder {} must receive I420", c.name);
            }
        }

        if candidates.len() >= 2 {
            let first = candidates[0].name;
            let second = candidates[1].name;
            mark_encoder_failed(first);
            let after_fail = build_encoder_candidates(VIDEO_CODEC_H264, 2000, 30).unwrap();
            assert_eq!(after_fail[0].name, second);
            assert!(!after_fail.iter().any(|c| c.name == first));

            for c in &candidates {
                mark_encoder_failed(c.name);
            }
            // Exhausting every candidate resets the blocklist for the next retry window.
            let reset = build_encoder_candidates(VIDEO_CODEC_H264, 2000, 30).unwrap();
            assert_eq!(reset[0].name, first);
        }
        reset_failed_encoders();
    }

    #[test]
    #[ignore = "requires GStreamer videotestsrc and H.264 plugins"]
    fn live_pipeline_adapts_without_reopening_the_source() {
        gst::init().unwrap();
        let initial = StreamEncodeParams {
            enc_w: 640,
            enc_h: 360,
            reported_w: 1280,
            reported_h: 720,
            fps: 30,
            bitrate_kbps: 1200,
            codec: VIDEO_CODEC_H264,
        };
        let candidates =
            build_encoder_candidates(initial.codec, initial.bitrate_kbps, initial.fps).unwrap();
        let cand = &candidates[0];
        // A live video source exercises the same negotiation as PipeWire without a desktop.
        let desc = format!(
            "videotestsrc is-live=true ! video/x-raw,width=640,height=360,framerate=30/1 ! \
             videorate name=pace drop-only=true max-rate=30 ! videoscale ! videoconvert ! \
             capsfilter name=scaled caps=\"video/x-raw,format={},width=640,height=360\" ! \
             {} ! appsink name=sink sync=false max-buffers=2 drop=true",
            cand.input_format, cand.stage
        );
        let pipe = gst::parse::launch(&desc)
            .unwrap()
            .dynamic_cast::<gst::Pipeline>()
            .unwrap();
        let sink = pipe
            .by_name("sink")
            .unwrap()
            .dynamic_cast::<gst_app::AppSink>()
            .unwrap();
        let params = Mutex::new(initial);
        pipe.set_state(gst::State::Playing).unwrap();
        let sample_width = || {
            let sample = sink
                .try_pull_sample(gst::ClockTime::from_seconds(2))
                .expect("encoded frame");
            sample
                .caps()
                .unwrap()
                .structure(0)
                .unwrap()
                .get::<i32>("width")
                .unwrap()
        };
        assert_eq!(sample_width(), 640);
        let low = StreamEncodeParams {
            enc_w: 320,
            enc_h: 180,
            fps: 15,
            bitrate_kbps: 500,
            ..initial
        };
        let locked = compute_stream_params(
            640., 360., 640, 360, 30, false, true, StreamNetworkTier::WanRelay, 410, 0,
            crate::models::RelayBudget {
                max_long_edge: 480,
                max_fps: 6,
                max_bitrate_kbps: 100,
            }.limit(ClientStreamQualityConfig::preset(LOCKED_ORIGINAL)),
        );
        assert_eq!((locked.enc_w, locked.enc_h, locked.fps), (640, 360, 5));
        for next in [low, locked, initial] {
            apply_pipewire_params(&pipe, &params, cand.input_format, next);
            assert!((0..12).any(|_| sample_width() == next.enc_w as i32));
            let enc = pipe.by_name("codec").unwrap();
            let scale = if enc.factory().unwrap().name() == "openh264enc" {
                1000
            } else {
                1
            };
            assert_eq!(enc.property::<u32>("bitrate"), next.bitrate_kbps * scale);
            assert_eq!(
                pipe.by_name("pace").unwrap().property::<i32>("max-rate"),
                next.fps as i32
            );
        }
        pipe.set_state(gst::State::Null).unwrap();
    }
}
