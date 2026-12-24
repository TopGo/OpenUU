import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
@preconcurrency import ScreenCaptureKit
import VideoToolbox

extension StreamNetworkTier {
    var prefersHEVC: Bool {
        self != .lan
    }

    func audioBitrate(videoBudget: RelayStreamBudget? = nil) -> Int {
        switch self {
        case .lan: return 128_000
        case .wanRelay: return 64_000
        case .wanDirect:
            // Audio shares the constrained path even when video is stalled.
            if let videoBudget, videoBudget.maxBitrateKbps <= 300 { return 64_000 }
            return 96_000
        }
    }
}

enum StreamQualityMode: UInt32, CaseIterable, Identifiable, Sendable, Equatable {
    case auto = 0
    case high = 1
    case locked = 5
    case balanced = 2
    case smooth = 3
    case low = 4
    case lanUnlimited = 99

    var id: UInt32 { rawValue }

    static func visibleCases(includeLanUnlimited: Bool) -> [StreamQualityMode] {
        includeLanUnlimited ? allCases : allCases.filter { $0 != .lanUnlimited }
    }

    var shortLabel: String {
        switch self {
        case .auto: return L10n.t("quality.auto")
        case .high: return L10n.t("quality.high")
        case .locked: return L10n.t("quality.locked")
        case .balanced: return L10n.t("quality.balanced")
        case .smooth: return L10n.t("quality.smooth")
        case .low: return L10n.t("quality.low")
        case .lanUnlimited: return L10n.t("quality.lan_unlimited")
        }
    }

    var detailLabel: String {
        switch self {
        case .auto: return L10n.t("quality.auto.detail")
        case .high: return L10n.t("quality.high.detail")
        case .locked: return L10n.t("quality.locked.detail")
        case .balanced: return L10n.t("quality.balanced.detail")
        case .smooth: return L10n.t("quality.smooth.detail")
        case .low: return L10n.t("quality.low.detail")
        case .lanUnlimited: return L10n.t("quality.lan_unlimited.detail")
        }
    }
}

struct ClientStreamQualityConfig: Sendable, Equatable {
    var mode: StreamQualityMode = .auto
    var maxLongEdge: Int = 0
    var maxFPS: Int = 0
    var maxBitrateKbps: Int = 0
    var preferHEVC: Bool = false
    var hevcUnsupported: Bool = false

    static let `default` = ClientStreamQualityConfig()
}

/// The transport supplies a ceiling, independently of the viewer's quality preset.
struct RelayStreamBudget: Equatable, Sendable {
    let maxLongEdge: Int
    let maxFPS: Int
    let maxBitrateKbps: Int

    // Rust owns the 1.5 s / 3.5 s ramp. These are average bitrate ceilings
    // for a full-size Original stream, separate from adaptive recovery tiers.
    var isOriginalRamp: Bool {
        maxLongEdge == 2560 && maxFPS == 30 &&
            (maxBitrateKbps == 1200 || maxBitrateKbps == 2600 || maxBitrateKbps == 4900)
    }

    init?(maxLongEdge: Int, maxFPS: Int, maxBitrateKbps: Int) {
        guard maxLongEdge >= 2, maxFPS > 0, maxBitrateKbps > 0 else { return nil }
        self.maxLongEdge = maxLongEdge
        self.maxFPS = maxFPS
        self.maxBitrateKbps = maxBitrateKbps
    }
}

/// Rust can replace a connection without disconnecting its predecessor first.
/// Rotate on the callback thread, before queued MainActor work can send old media.
final class HostCaptureGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    var current: UInt64 { lock.withLock { value } }

    /// Only use for the nonblocking Rust media/topology queue writes. The Rust
    /// session lock is released before on_status advances this generation.
    func sendIfCurrent(_ session: UInt64, _ send: () -> Void) {
        lock.withLock {
            if value == session { send() }
        }
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.withLock {
            value &+= 1
            return value
        }
    }
}

/// A resolution change costs a new encoder, an IDR and a decoder reconfiguration.
/// Accept lower limits immediately. A sustained rise can skip intermediate sizes.
struct RelayResizePolicy {
    private(set) var pending: RelayStreamBudget?

    mutating func apply(_ budget: RelayStreamBudget?, previous: RelayStreamBudget?) -> RelayStreamBudget? {
        // An Auto budget can arrive before the viewer selects Original.
        // Do not spend the first two seconds of its ramp at the old size.
        guard let budget, !budget.isOriginalRamp, let previous, budget.maxLongEdge > previous.maxLongEdge else {
            pending = nil
            return budget
        }
        pending = budget
        return RelayStreamBudget(maxLongEdge: previous.maxLongEdge,
                                 maxFPS: budget.maxFPS, maxBitrateKbps: budget.maxBitrateKbps)
    }

    mutating func finish() -> RelayStreamBudget? {
        defer { pending = nil }
        return pending
    }
}

/// Multi-pass post-motion residual refinement state machine.
/// After rapid motion or scrolling stops for `idleRefinementDelay` (180–250 ms), re-encodes the final static frame
/// up to `maxPasses` times so VideoToolbox spends delta-frame budgets purely on high-frequency text residuals,
/// terminating early as soon as an encoded refinement delta drops below `doneBytes` (512 B).
struct IdleRefinementState: Sendable {
    static let maxPasses = 6
    static let doneBytes = 512

    private(set) var passesRemaining = 0
    private(set) var liveSequence: UInt64 = 0

    @discardableResult
    mutating func armForFreshFrame() -> UInt64 {
        liveSequence &+= 1
        passesRemaining = Self.maxPasses
        return liveSequence
    }

    mutating func reset() {
        liveSequence &+= 1
        passesRemaining = 0
    }

    mutating func takePass(for sequence: UInt64) -> Bool {
        guard sequence == liveSequence, passesRemaining > 0 else { return false }
        passesRemaining -= 1
        return true
    }

    mutating func shouldScheduleNextPass(for sequence: UInt64, encodedBytes: Int) -> Bool {
        guard sequence == liveSequence else { return false }
        if encodedBytes < Self.doneBytes {
            passesRemaining = 0
            return false
        }
        return passesRemaining > 0
    }

    static func followUpDelay(frameInterval: TimeInterval) -> TimeInterval {
        max(0.040, frameInterval)
    }
}

/// Bound recovery by a round trip plus decoder time. The transport already
/// throttles loss reports. Coalesce duplicate surface requests in this interval.
struct WANKeyframePolicy {
    private var lastForced: TimeInterval?

    mutating func submitted(at now: TimeInterval) { lastForced = now }

    func wait(at now: TimeInterval, rttMs: UInt32) -> TimeInterval {
        guard let lastForced else { return 0 }
        let interval = min(0.9, max(0.4, 0.2 + Double(rttMs) / 1000))
        return max(0, lastForced + interval - now)
    }
}

/// Keep all relay thresholds together so a change in any limit triggers a live update.
struct RelayRTTProfile: Equatable, Sendable {
    private let thresholdMs: UInt32
    let maxLongEdge: Int
    let maxFPS: Int
    let maxAutoBitrate: Int

    private static let profiles = [
        Self(thresholdMs: 260, maxLongEdge: 1280, maxFPS: 18, maxAutoBitrate: 1_200_000),
        Self(thresholdMs: 250, maxLongEdge: 1600, maxFPS: 18, maxAutoBitrate: 2_500_000),
        Self(thresholdMs: 180, maxLongEdge: 1600, maxFPS: 22, maxAutoBitrate: 2_500_000),
        Self(thresholdMs: 160, maxLongEdge: 1600, maxFPS: 22, maxAutoBitrate: 5_000_000),
        Self(thresholdMs: 120, maxLongEdge: 1920, maxFPS: 26, maxAutoBitrate: 5_000_000),
        Self(thresholdMs: 110, maxLongEdge: 1920, maxFPS: 26, maxAutoBitrate: 9_500_000)
    ]
    private static let healthy = Self(thresholdMs: 0, maxLongEdge: 1920, maxFPS: 30, maxAutoBitrate: 9_500_000)

    static func resolve(_ rttMs: UInt32, previous: Self? = nil) -> Self {
        // Back off immediately, but require a 12 ms margin before raising quality.
        // Small RTT oscillations near a resize boundary otherwise force repeated IDRs.
        profiles.first { profile in
            let wasAbove = (previous?.thresholdMs ?? 0) >= profile.thresholdMs
            return rttMs >= profile.thresholdMs - (wasAbove ? 12 : 0)
        } ?? healthy
    }
}

/// The host observes its own RTT independently of the Android auto preset.
/// Only relax a limit once RTT has moved clearly below its entry threshold.
enum DirectRTTProfile: UInt32, CaseIterable, Sendable {
    case fast = 0, medium = 65, reducedFPS = 95, slow = 140, reducedBitrate = 160

    static func resolve(_ ms: UInt32, previous: Self? = nil) -> Self {
        for band in allCases.reversed() where band != .fast {
            let margin: UInt32 = (previous?.rawValue ?? 0) >= band.rawValue ? 12 : 0
            if ms >= band.rawValue - margin { return band }
        }
        return .fast
    }

    var maxLongEdge: Int {
        switch self {
        case .fast: 2560
        case .medium, .reducedFPS: 1600
        case .slow, .reducedBitrate: 1280
        }
    }

    var maxFPS: Int { self == .fast || self == .medium ? 45 : 30 }
}

/// One timer drives both congestion recovery and relay startup. New pressure
/// supersedes the pending step, including the last step of a running ramp.
struct CaptureRateControl: Sendable {
    enum Ramp: Int, Sendable {
        case initial = 2_000_000
        case intermediate = 5_000_000
    }

    private let isRelay: Bool
    private(set) var level = 0
    private(set) var ramp: Ramp?

    init(isRelay: Bool) {
        self.isRelay = isRelay
        ramp = isRelay ? .initial : nil
    }

    var nextDelayMs: Int? {
        if level > 0 { return isRelay ? 10_000 : 8_000 }
        switch ramp {
        case .initial: return 1_500
        case .intermediate: return 2_000
        case nil: return nil
        }
    }

    mutating func recordCongestion() {
        level = min(level + 1, isRelay ? 3 : 2)
        if ramp != nil { ramp = .initial }
    }

    mutating func advance() {
        if level > 0 {
            level -= 1
        } else {
            ramp = ramp == .initial ? .intermediate : nil
        }
    }
}

/// Captures a single macOS window via ScreenCaptureKit and hardware-encodes frames via VideoToolbox (H.264 / HEVC Annex-B).
final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct SendableSampleBuffer: @unchecked Sendable {
        let value: CMSampleBuffer
    }
    private var stream: SCStream?
    private var compressionSession: VTCompressionSession?
    private var encoderCache: [String: VTCompressionSession] = [:]
    private var activeEncoderWidth: Int32 = 0
    private var activeEncoderHeight: Int32 = 0
    private let captureQueue = DispatchQueue(label: "ren.onekb.openuu.capture", qos: .userInteractive)
    private var targetWindowID: UInt32 = 0
    /// Always reports the 2x Retina logical-equivalent dimensions in packet headers so the Client window
    /// never resizes or shifts mouse coordinates when internal capture resolution scales down during video motion.
    private var encodedWidth: UInt16 = 0
    private var encodedHeight: UInt16 = 0
    private var forceNextKeyframe = true
    private var currentFilter: SCContentFilter?
    private var currentConfig: SCStreamConfiguration?
    private var updatingConfig = false
    private var configDirty = false
    private var wanStatsStart: TimeInterval = 0
    private var wanStatsBytes = 0
    private var wanStatsFrames = 0
    private var wanStatsIDRs = 0
    private var currentFPS: Int = 60
    private var lastTrackedSize: CGSize = .zero
    private(set) var isFloatingPopover: Bool = false
    private var streamPaused: Bool = false
    private var isNativeMenuPopover: Bool = false
    private var hasDetectedAlphaTrim: Bool = false
    var captureScaleFactor: CGFloat = 2.0
    var dynamicResolutionEnabled: Bool = true
    var networkTier: StreamNetworkTier = .lan {
        didSet {
            if oldValue != networkTier {
                relayBudget = nil
                directRTT = nil
            }
        }
    }
    var linkRTTMs: UInt32 = 0
    var clientQuality: ClientStreamQualityConfig = .default
    var relayBudget: RelayStreamBudget?
    // Direct paths can have a temporary startup or congestion budget.
    private var activeTransportBudget: RelayStreamBudget? {
        (networkTier == .lan || isLanUnlimitedActive) ? nil : relayBudget
    }
    private var directRTT: DirectRTTProfile?
    private var directProfile: DirectRTTProfile { directRTT ?? .resolve(linkRTTMs) }
    private var pendingDirectResize: DispatchWorkItem?
    private var relayProfile = RelayRTTProfile.resolve(0)
    private var rateControl = CaptureRateControl(isRelay: false)
    private var congestionLevel: Int { rateControl.level }
    private var rateUpdate: DispatchWorkItem?
    private var relayResize = RelayResizePolicy()
    private var pendingResize: DispatchWorkItem?
    private var keyframePolicy = WANKeyframePolicy()
    private var pendingKeyframe: DispatchWorkItem?
    private var encoderGeneration: UInt64 = 0
    private var activeEncoderRequestedHEVC: Bool = false
    private var isLanUnlimitedActive: Bool {
        networkTier != .wanRelay && clientQuality.mode == .lanUnlimited
    }

    private static func displayMaxRefreshRate() -> Int {
        var displayCount: UInt32 = 0
        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
        if CGGetActiveDisplayList(UInt32(activeDisplays.count), &activeDisplays, &displayCount) == .success,
           displayCount > 0 {
            var maxHz = 0
            for i in 0..<Int(displayCount) {
                if let mode = CGDisplayCopyDisplayMode(activeDisplays[i]) {
                    let hz = Int(mode.refreshRate.rounded())
                    if hz > maxHz { maxHz = hz }
                }
            }
            if maxHz >= 60 { return min(240, maxHz) }
        }
        if let mode = CGDisplayCopyDisplayMode(CGMainDisplayID()) {
            let hz = Int(mode.refreshRate.rounded())
            if hz >= 60 { return min(240, hz) }
        }
        return 120
    }

    private func prefersHEVCForDimensions(width: Int, height: Int) -> Bool {
        if clientQuality.hevcUnsupported || isFloatingPopover { return false }
        if isLanUnlimitedActive && max(width, height) > 4096 { return true }
        return prefersHEVC
    }

    private var prefersHEVC: Bool {
        !clientQuality.hevcUnsupported && !isFloatingPopover && (
            networkTier.prefersHEVC || clientQuality.preferHEVC ||
            clientQuality.mode == .smooth || clientQuality.mode == .low
        )
    }
    private var pixelCropRect: (x: Int, y: Int, w: Int, h: Int)?
    private var croppedPixelBuffer: CVPixelBuffer?
    private var lastEncodedPixelBuffer: CVPixelBuffer?
    private var lastEncodedPTS: CMTime = .invalid
    private var encodedFrameCount: UInt64 = 0
    private var resizeDropBudget: Int = 0
    private var expectedCaptureWidth: Int = 0
    private var expectedCaptureHeight: Int = 0
    private var idleRefineWorkItem: DispatchWorkItem?
    private var idleRefinement = IdleRefinementState()
    private var inputProbeWorkItem: DispatchWorkItem?
    private var inputProbeGeneration: UInt64 = 0

    var onEncodedFrame: ((_ codec: UInt8, _ flags: UInt8, _ windowID: UInt32, _ ptsUS: UInt64, _ width: UInt16, _ height: UInt16, _ data: Data) -> Void)?
    var onContentInsetDetected: ((_ windowID: UInt32, _ insetOrigin: CGPoint, _ croppedLogicalSize: CGSize) -> Void)?
    var onStreamStopped: ((_ windowID: UInt32, _ errorDescription: String) -> Void)?

    /// Ensures small floating popovers/context menus meet hardware H.264/HEVC encoder & decoder minimum dimensions.
    private func normalizedEncodeDimensions(width: Int, height: Int, isPopover: Bool) -> (w: Int, h: Int) {
        var w = max(2, width & ~1)
        var h = max(2, height & ~1)
        if isPopover && (w < 128 || h < 128) {
            let scale = max(128.0 / CGFloat(w), 128.0 / CGFloat(h))
            w = max(128, Int(ceil(CGFloat(w) * scale)) & ~1)
            h = max(128, Int(ceil(CGFloat(h) * scale)) & ~1)
        }
        if clientQuality.mode != .locked, let cap = activeTransportBudget?.maxLongEdge, max(w, h) > cap {
            let scale = CGFloat(cap) / CGFloat(max(w, h))
            let minimum = isPopover ? min(128, cap & ~1) : 2
            w = max(minimum, Int((CGFloat(w) * scale).rounded()) & ~1)
            h = max(minimum, Int((CGFloat(h) * scale).rounded()) & ~1)
        }
        return (w, h)
    }

    /// Computes steady, non-oscillating pixel dimensions for capture & H.264/HEVC encoding.
    /// Preserves native 2x Retina / 1x physical backing resolution up to clean tier & client-quality budgets.
    func effectiveEncodeDimensions(for logicalSize: CGSize) -> (w: Int, h: Int) {
        let baseScale = max(1.0, captureScaleFactor)
        let nativeW = max(2.0, logicalSize.width * baseScale)
        let nativeH = max(2.0, logicalSize.height * baseScale)

        let rawW: Int
        let rawH: Int
        if isFloatingPopover || isLanUnlimitedActive {
            rawW = max(2, Int(nativeW.rounded()) & ~1)
            rawH = max(2, Int(nativeH.rounded()) & ~1)
        } else {
            var targetMaxPx: CGFloat
            if dynamicResolutionEnabled {
                switch networkTier {
                case .lan:
                    targetMaxPx = 3200.0
                case .wanDirect:
                    let congestionCap = congestionLevel >= 2 ? 1280 : (congestionLevel == 1 ? 1600 : 2560)
                    targetMaxPx = CGFloat(min(directProfile.maxLongEdge, congestionCap))
                case .wanRelay:
                    let congestionCap = congestionLevel >= 2 ? 1280 : (congestionLevel == 1 ? 1600 : 1920)
                    targetMaxPx = CGFloat(activeTransportBudget?.maxLongEdge ?? min(relayProfile.maxLongEdge, congestionCap))
                }
            } else {
                targetMaxPx = switch networkTier {
                case .wanRelay: 2560.0
                case .lan, .wanDirect: 3840.0
                }
            }

            switch clientQuality.mode {
            case .auto:
                if congestionLevel >= 2 {
                    targetMaxPx = min(targetMaxPx, 1280.0)
                } else if congestionLevel == 1 {
                    targetMaxPx = min(targetMaxPx, 1600.0)
                }
            case .high, .lanUnlimited:
                targetMaxPx = max(targetMaxPx, networkTier == .lan ? 3200.0 : 2560.0)
            case .locked:
                // Fix the scale for this source across path, RTT and budget changes.
                // The client can still impose a smaller decoder limit.
                targetMaxPx = 2560
            case .balanced:
                targetMaxPx = min(targetMaxPx, 1920.0)
            case .smooth:
                targetMaxPx = min(targetMaxPx, 1280.0)
            case .low:
                targetMaxPx = min(targetMaxPx, 960.0)
            }

            if clientQuality.maxLongEdge > 0 {
                let minimum = clientQuality.mode == .locked || usesOriginalRelayRamp ? 2 : (activeTransportBudget == nil ? 640 : 480)
                targetMaxPx = min(targetMaxPx, CGFloat(max(minimum, clientQuality.maxLongEdge)))
            }

            let maxNativeEdge = max(1.0, max(nativeW, nativeH))
            if maxNativeEdge > targetMaxPx {
                let scale = targetMaxPx / maxNativeEdge
                rawW = max(2, Int((nativeW * scale).rounded()) & ~1)
                rawH = max(2, Int((nativeH * scale).rounded()) & ~1)
            } else {
                rawW = max(2, Int(nativeW.rounded()) & ~1)
                rawH = max(2, Int(nativeH.rounded()) & ~1)
            }
        }
        return normalizedEncodeDimensions(width: rawW, height: rawH, isPopover: isFloatingPopover)
    }

    private var usesOriginalRelayRamp: Bool {
        networkTier == .wanRelay && (clientQuality.mode == .high || clientQuality.mode == .lanUnlimited) && !isFloatingPopover &&
            (activeTransportBudget?.isOriginalRamp ?? true)
    }

    // Preserve the 0.10.3 cadence. RTT only affects frame rate on this ramp.
    private static func originalRelayFPS(_ rttMs: UInt32) -> Int {
        rttMs >= 250 ? 18 : rttMs >= 160 ? 20 : 24
    }

    /// Original quality can spend the full transport allowance. During a probe
    /// the encoder may still be at 480 px while the bitrate is already rising.
    private var originalRelayBitrate: Int? {
        guard networkTier == .wanRelay, clientQuality.mode == .high || clientQuality.mode == .locked || clientQuality.mode == .lanUnlimited,
              !isFloatingPopover, let budget = activeTransportBudget else { return nil }
        let clientCap = clientQuality.maxBitrateKbps > 0 ? clientQuality.maxBitrateKbps : 9_500
        return min(9_500, budget.maxBitrateKbps, clientCap) * 1_000
    }

    private var directDetail: Bool {
        networkTier == .wanDirect && (clientQuality.mode == .high || clientQuality.mode == .locked) && !isFloatingPopover
    }

    private var coalesceKeyframes: Bool {
        networkTier == .wanRelay || (networkTier == .wanDirect && !isFloatingPopover)
    }

    func effectiveTargetFPS(baseFPS: Int, encodedPixels: Int) -> Int {
        if isLanUnlimitedActive {
            return Self.displayMaxRefreshRate()
        }
        var tierCap: Int
        switch networkTier {
        case .lan:
            tierCap = max(20, min(60, baseFPS))
        case .wanDirect:
            let cap = congestionLevel >= 1 ? 30 : directProfile.maxFPS
            tierCap = max(20, min(cap, baseFPS))
        case .wanRelay:
            let congestionCap = congestionLevel >= 2 ? 18 : (congestionLevel == 1 ? 22 : 30)
            tierCap = min(activeTransportBudget?.maxFPS ?? min(relayProfile.maxFPS, congestionCap), max(15, baseFPS))
        }

        switch clientQuality.mode {
        case .auto:
            if congestionLevel >= 2 {
                tierCap = min(tierCap, 24)
            }
        case .high, .locked, .lanUnlimited:
            tierCap = min(tierCap, 60)
        case .balanced:
            tierCap = min(tierCap, 45)
        case .smooth:
            tierCap = min(tierCap, 30)
        case .low:
            tierCap = min(tierCap, 24)
        }

        if clientQuality.mode == .locked {
            if clientQuality.maxFPS > 0 { tierCap = min(tierCap, clientQuality.maxFPS) }
            if let budget = activeTransportBudget { tierCap = min(tierCap, budget.maxFPS) }
            if !isFloatingPopover && networkTier != .lan && encodedPixels > 0 {
                // Estimate the cadence from the available bits per frame, never
                // feeding the reduced cadence back into the bitrate calculation.
                let bps = targetBitrate(pixels: encodedPixels, fps: tierCap)
                let detailFPS = Int(Double(bps) / (Double(encodedPixels) * 0.08))
                tierCap = min(tierCap, detailFPS)
            }
            return max(1, tierCap)
        }
        if usesOriginalRelayRamp {
            let cap = congestionLevel >= 2 ? 18 : (congestionLevel == 1 ? 20 : 24)
            if clientQuality.maxFPS > 0 { tierCap = min(tierCap, clientQuality.maxFPS) }
            return min(tierCap, cap, Self.originalRelayFPS(linkRTTMs))
        }
        if clientQuality.maxFPS > 0 {
            tierCap = min(tierCap, max(activeTransportBudget == nil ? 15 : 6, clientQuality.maxFPS))
        }
        if let budget = activeTransportBudget {
            if directDetail && encodedPixels >= 960 * 540 {
                // Preserve the negotiated pixel count. At HD resolutions
                // reduce cadence first, without reducing the bitrate again.
                let clientCap = clientQuality.maxBitrateKbps
                let kbps = min(budget.maxBitrateKbps, clientCap > 0 ? clientCap : budget.maxBitrateKbps)
                if kbps < 6_900 {
                    let fps = Int((Double(kbps) * 1_000 / (Double(encodedPixels) * 0.09)).rounded())
                    tierCap = min(tierCap, max(8, fps))
                }
            }
            if let bps = originalRelayBitrate, budget.maxLongEdge > 960, encodedPixels > 960 * 540 {
                // Keep the full cadence at 1440p and on smaller windows.
                let largeDesktop = encodedPixels > 1600 * 900
                if bps >= 6_900_000 || (!largeDesktop && bps == 3_500_000 && budget.maxFPS == 24) {
                    return min(tierCap, budget.maxFPS)
                }
                // Spend more bits per frame on text over moving video. Keep
                // small windows and bitrate probes at the old size responsive.
                if budget.maxLongEdge == 1280 && budget.maxBitrateKbps == 750 {
                    tierCap = min(tierCap, 10)
                } else if largeDesktop && (3_500_000...4_300_000).contains(bps) {
                    // Keep the 18 fps desktop cadence across both tiers so
                    // a bitrate increase goes toward sharper text.
                    tierCap = min(tierCap, 18)
                } else if budget.maxLongEdge >= 1280 && bps < 3_500_000 {
                    // A 1080p desktop has 2.25x as many pixels as 720p.
                    // Let the same budget fund fewer frames while the relay
                    // measures capacity, including when the client caps bps.
                    let detailFPS = Int((Double(bps) / (Double(encodedPixels) * 0.105)).rounded())
                    let floorFPS = encodedPixels > 1280 * 720 ? 6 : 12
                    tierCap = min(tierCap, max(floorFPS, min(18, detailFPS)))
                } else {
                    let detailFPS = Int((Double(bps) / (Double(encodedPixels) * 0.09)).rounded())
                    // Avoid slowing down small windows on a rate increase.
                    let floorFPS = bps >= 4_300_000 ? 24 : 15
                    tierCap = min(tierCap, max(floorFPS, budget.maxFPS * 3 / 4, detailFPS))
                }
            }
            return min(tierCap, budget.maxFPS)
        }
        return max(15, tierCap)
    }

    func idleRefinementDelay(frameInterval: TimeInterval) -> TimeInterval? {
        guard !isFloatingPopover, !isLanUnlimitedActive else { return nil }
        if (clientQuality.mode == .high || clientQuality.mode == .lanUnlimited), let bps = originalRelayBitrate, bps >= 1_100_000 {
            // At 6 fps the next capture is already 167 ms away. Allow for
            // scheduling jitter so a moving desktop does not get duplicate frames.
            return max(0.180, frameInterval * 1.5)
        }
        guard (activeTransportBudget?.maxFPS ?? 60) > 10,
              clientQuality.mode != .locked || frameInterval < 0.1 else { return nil }
        return 0.180
    }

    func startCapture(
        window: SCWindow,
        fps: Int = 60,
        scaleFactor: CGFloat = 2.0,
        treatAsFloatingPopover: Bool? = nil
    ) async throws {
        await stopCapture()
        // Build filter first so we can read the window's true backing `pointPixelScale` (1.0 on 1x Mac mini
        // external monitors, 2.0 on Retina displays) instead of assuming 2.0 and mismatching buffer dimensions!
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let filterScale = CGFloat(max(1.0, filter.pointPixelScale))

        self.targetWindowID = window.windowID
        self.currentFPS = fps
        self.isFloatingPopover = treatAsFloatingPopover ?? (window.windowLayer > 0)
        // Native macOS context/popup menus (`NSMenu`, `kCGPopUpMenuWindowLevel` == 101) use `NSVisualEffectView`
        // (`CABackdropLayer`) without custom outer transparent shadow margins. Capturing them with
        // `shouldBeOpaque = true` ensures ScreenCaptureKit renders an opaque system menu material in both
        // Light Mode and Dark Mode instead of leaving the backdrop transparent black!
        self.isNativeMenuPopover = self.isFloatingPopover && (window.windowLayer >= 100)
        self.hasDetectedAlphaTrim = isNativeMenuPopover
        self.pixelCropRect = nil
        self.croppedPixelBuffer = nil
        self.lastEncodedPixelBuffer = nil
        self.lastEncodedPTS = .invalid
        self.encodedFrameCount = 0
        self.resizeDropBudget = 0
        self.captureScaleFactor = min(scaleFactor, max(1.0, filterScale))
        self.lastTrackedSize = window.frame.size

        // Wire headers always carry 2x Retina-equivalent logical dimensions so Clients compute `logical = header / 2`.
        let reportedW = max(2, Int(window.frame.width * 2.0) & ~1)
        let reportedH = max(2, Int(window.frame.height * 2.0) & ~1)
        self.encodedWidth = UInt16(reportedW)
        self.encodedHeight = UInt16(reportedH)
        self.forceNextKeyframe = true

        resetRateControl()
        let (encW, encH) = effectiveEncodeDimensions(for: window.frame.size)
        self.expectedCaptureWidth = encW
        self.expectedCaptureHeight = encH
        try activateEncoder(width: Int32(encW), height: Int32(encH), fps: fps)

        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: encW * encH)
        let useBGRA = isFloatingPopover && !isNativeMenuPopover
        let config = SCStreamConfiguration()
        config.width = encW
        config.height = encH
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        // For custom floating popovers (`0 < windowLayer < 100`, e.g. WeChat emoji picker), use BGRA so we can
        // auto-trim transparent custom shadow margins! For native menus (`>= 100`) and normal windows, use `420f`.
        config.pixelFormat = useBGRA
            ? kCVPixelFormatType_32BGRA
            : kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        Self.applyCanonicalSRGBStreamConfig(config, isBGRA: useBGRA)
        config.showsCursor = false
        config.queueDepth = 6
        config.scalesToFit = true
        if #available(macOS 14.0, *) {
            // Always force `.best` so ScreenCaptureKit samples from the crisp 2x Retina backing store instead of
            // dropping to 1x nominal resolution!
            config.captureResolution = .best
            config.ignoreShadowsDisplay = true
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipDisplay = true
            config.ignoreGlobalClipSingleWindow = true
            // Keep opaque backing for normal windows and native `NSMenu` context menus; keep transparent
            // only for custom app popovers (`0 < windowLayer < 100`) until shadow-trim check completes.
            config.shouldBeOpaque = !useBGRA
            config.presenterOverlayPrivacyAlertSetting = .never
        }
        if #available(macOS 14.2, *) {
            // Each child window / Mini Program / floating popover is captured as its own independent stream by
            // `MultiWindowCaptureManager`, so never composite child windows into the parent window's backing frame.
            config.includeChildWindows = false
        }

        self.currentFilter = filter
        self.currentConfig = config

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        captureQueue.sync {
            self.stream = scStream
        }
        do {
            try await scStream.startCapture()
        } catch {
            captureQueue.sync {
                if self.stream === scStream {
                    self.stream = nil
                }
            }
            throw error
        }

        scheduleInitialScreenshotFallbacks(scStream: scStream, filter: filter, config: config)
    }

    private func scheduleInitialScreenshotFallbacks(
        scStream: SCStream,
        filter: SCContentFilter,
        config: SCStreamConfiguration
    ) {
        // Guarantee an immediate IDR keyframe even when a newly opened window is completely static
        // (e.g. WeChat Image Viewer showing a still photo) or resides on another macOS Space where
        // SCStream may not push an initial damage frame until interacted with. Retry at 450ms in case
        // the window backing store was still initializing at 140ms.
        Task { [weak self] in
            for delayMs in [140, 450, 900] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self else { return }
                let needsInitialFallback: Bool = self.captureQueue.sync {
                    self.stream === scStream && self.encodedFrameCount == 0
                }
                guard needsInitialFallback else { return }
                if let shotBuffer = try? await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: filter,
                    configuration: config
                ) {
                    let wrapped = SendableSampleBuffer(value: shotBuffer)
                    self.captureQueue.async { [weak self] in
                        guard let self, self.stream === scStream, self.encodedFrameCount == 0 else { return }
                        self.forceNextKeyframe = true
                        self.encodeCapturedSampleBuffer(wrapped.value, ignoreIdleStatus: true)
                    }
                }
            }
        }
    }

    /// Captures an entire macOS display (Full Remote Desktop mode) using `SCContentFilter(display:excludingWindows:)`.
    func startDesktopCapture(
        display: SCDisplay,
        windowID: UInt32,
        fps: Int = 45,
        scaleFactor: CGFloat = 2.0,
        excludeInputHUDs: Bool = true
    ) async throws {
        await stopCapture()
        var excludedWindows: [SCWindow] = []
        if excludeInputHUDs,
           let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) {
            excludedWindows = content.windows.filter { win in
                let bid = (win.owningApplication?.bundleIdentifier ?? "").lowercased()
                return bid.contains("cursoruiviewservice") ||
                    bid == "com.apple.textinputswitcher" ||
                    bid == "com.apple.textinputmenuagent" ||
                    bid.contains(".inputmethod.")
            }
        }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        let filterScale = CGFloat(max(1.0, filter.pointPixelScale))

        self.targetWindowID = windowID
        self.currentFPS = fps
        self.isFloatingPopover = false
        self.isNativeMenuPopover = false
        self.hasDetectedAlphaTrim = false
        self.pixelCropRect = nil
        self.croppedPixelBuffer = nil
        self.lastEncodedPixelBuffer = nil
        self.lastEncodedPTS = .invalid
        self.encodedFrameCount = 0
        self.resizeDropBudget = 0
        self.captureScaleFactor = min(scaleFactor, filterScale)
        let logicalSize = CGSize(width: CGFloat(display.width), height: CGFloat(display.height))
        self.lastTrackedSize = logicalSize

        let reportedW = max(2, Int(logicalSize.width * 2.0) & ~1)
        let reportedH = max(2, Int(logicalSize.height * 2.0) & ~1)
        self.encodedWidth = UInt16(reportedW)
        self.encodedHeight = UInt16(reportedH)
        self.forceNextKeyframe = true

        resetRateControl()
        let (encW, encH) = effectiveEncodeDimensions(for: logicalSize)
        self.expectedCaptureWidth = encW
        self.expectedCaptureHeight = encH
        try activateEncoder(width: Int32(encW), height: Int32(encH), fps: fps)

        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: encW * encH)
        let config = SCStreamConfiguration()
        config.width = encW
        config.height = encH
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        Self.applyCanonicalSRGBStreamConfig(config, isBGRA: false)
        config.showsCursor = false
        config.queueDepth = 6
        config.scalesToFit = true
        if #available(macOS 14.0, *) {
            config.captureResolution = .best
            config.shouldBeOpaque = true
            config.presenterOverlayPrivacyAlertSetting = .never
        }

        self.currentFilter = filter
        self.currentConfig = config

        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)
        captureQueue.sync {
            self.stream = scStream
        }
        do {
            try await scStream.startCapture()
        } catch {
            captureQueue.sync {
                if self.stream === scStream {
                    self.stream = nil
                }
            }
            throw error
        }

        scheduleInitialScreenshotFallbacks(scStream: scStream, filter: filter, config: config)
    }

    func checkWindowSizeNow() {
        captureQueue.async { [weak self] in
            guard let self, self.targetWindowID != 0, !self.isFloatingPopover else { return }
            self.checkWindowSizeOnQueue(windowID: self.targetWindowID, fps: self.currentFPS)
        }
    }

    func updateWindowLogicalSize(_ logicalSize: CGSize) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            self.handleDetectedWindowLogicalSize(logicalSize, fps: self.currentFPS)
        }
    }

    private func checkWindowSizeOnQueue(windowID: UInt32, fps: Int) {
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = infoList.first,
              let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: boundsDict),
              rect.width >= 60, rect.height >= 60 else {
            return
        }
        handleDetectedWindowLogicalSize(rect.size, fps: fps)
    }

    private func handleDetectedWindowLogicalSize(_ newLogicalSize: CGSize, fps: Int, forceReconfigure: Bool = false) {
        let minW: CGFloat = isFloatingPopover ? 40 : 60
        let minH: CGFloat = isFloatingPopover ? 22 : 60
        guard newLogicalSize.width >= minW,
              newLogicalSize.height >= minH,
              let stream = self.stream,
              let cfg = self.currentConfig else {
            return
        }
        let sizeChanged = abs(newLogicalSize.width - self.lastTrackedSize.width) > 2 ||
                          abs(newLogicalSize.height - self.lastTrackedSize.height) > 2
        guard sizeChanged || forceReconfigure else { return }
        self.lastTrackedSize = newLogicalSize
        let reportedW = max(2, Int(newLogicalSize.width * 2.0) & ~1)
        let reportedH = max(2, Int(newLogicalSize.height * 2.0) & ~1)
        self.encodedWidth = UInt16(reportedW)
        self.encodedHeight = UInt16(reportedH)

        let (encW, encH) = effectiveEncodeDimensions(for: newLogicalSize)
        guard encW != Int(self.activeEncoderWidth) || encH != Int(self.activeEncoderHeight) ||
              encW != self.expectedCaptureWidth || encH != self.expectedCaptureHeight || forceReconfigure else { return }

        let resized = encW != expectedCaptureWidth || encH != expectedCaptureHeight
        if resized {
            // Old-size buffers cannot be replayed into the replacement encoder.
            lastEncodedPixelBuffer = nil
            idleRefineWorkItem?.cancel()
            idleRefineWorkItem = nil
            idleRefinement.reset()
            resizeDropBudget = networkTier == .wanRelay || activeTransportBudget != nil ? max(1, fps / 6) : 6
        }
        if isFloatingPopover {
            self.pixelCropRect = nil
            self.croppedPixelBuffer = nil
            self.hasDetectedAlphaTrim = isNativeMenuPopover
        }
        self.expectedCaptureWidth = encW
        self.expectedCaptureHeight = encH
        self.forceNextKeyframe = true
        cfg.width = encW
        cfg.height = encH
        if clientQuality.mode == .locked || originalRelayBitrate != nil || (directDetail && activeTransportBudget != nil) {
            // A window resize can change the detail cap without a new budget.
            let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: encW * encH)
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        }
        self.invalidateAllEncoders()
        do {
            try activateEncoder(width: Int32(encW), height: Int32(encH), fps: fps)
        } catch {
            OpenUULogger.shared.error("CAPTURE", "encoder resize failed code=\((error as NSError).code)")
            stream.stopCapture(completionHandler: nil)
            self.stream(stream, didStopWithError: error)
            return
        }
        applyStreamConfiguration(stream, cfg)
        if (resized && networkTier == .wanRelay) || networkTier == .wanDirect {
            // A static desktop may not send another damage event after a
            // resize or codec change. A normal first frame cancels this retry.
            let generation = encoderGeneration
            captureQueue.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self] in
                guard let self, self.encoderGeneration == generation, self.forceNextKeyframe else { return }
                self.requestKeyframeOnQueue()
            }
        }
    }

    /// Never let an earlier, slower upgrade finish after a bandwidth drop.
    /// Changes made during an outstanding update are applied in one follow-up.
    private func applyStreamConfiguration(_ stream: SCStream, _ cfg: SCStreamConfiguration, retry: Bool = true) {
        if updatingConfig {
            configDirty = true
            return
        }
        updatingConfig = true
        configDirty = false
        stream.updateConfiguration(cfg) { [weak self] error in
            let code = (error as NSError?)?.code
            self?.captureQueue.async { [weak self] in
                guard let self, self.stream === stream else { return }
                self.updatingConfig = false
                if let code {
                    OpenUULogger.shared.warn("CAPTURE", "stream configuration failed code=\(code)")
                }
                if self.configDirty {
                    self.applyStreamConfiguration(stream, cfg)
                } else if code != nil && retry {
                    self.applyStreamConfiguration(stream, cfg, retry: false)
                }
            }
        }
    }

    func setDynamicResolutionEnabled(_ enabled: Bool) {
        captureQueue.async { [weak self] in
            guard let self, self.dynamicResolutionEnabled != enabled else { return }
            self.dynamicResolutionEnabled = enabled
            if self.networkTier == .wanDirect {
                self.reconcileLiveStreamParameters(allowDirectUpgrade: true)
            } else {
                self.handleDetectedWindowLogicalSize(self.lastTrackedSize, fps: self.currentFPS, forceReconfigure: true)
            }
        }
    }

    func setNetworkTier(_ tier: StreamNetworkTier, rttMs: UInt32 = 0) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            let previousTier = self.networkTier
            let previousProfile = self.directProfile
            let previousRTT = self.linkRTTMs
            self.networkTier = tier
            self.linkRTTMs = rttMs
            if previousTier != tier {
                // A live fallback needs the same slow start as a new relay session.
                // On a direct upgrade, retire relay timers without losing a pending IDR.
                let needsKeyframe = self.pendingKeyframe != nil
                self.clearWANTimers()
                self.resetRateControl()
                self.reconcileLiveStreamParameters()
                if needsKeyframe { self.requestKeyframeOnQueue() }
                return
            } else if tier == .wanRelay {
                if self.activeTransportBudget != nil {
                    guard self.usesOriginalRelayRamp,
                          Self.originalRelayFPS(previousRTT) != Self.originalRelayFPS(rttMs) else { return }
                } else {
                    let profile = RelayRTTProfile.resolve(rttMs, previous: self.relayProfile)
                    guard profile != self.relayProfile else { return }
                    self.relayProfile = profile
                }
            } else if tier == .wanDirect {
                let profile = DirectRTTProfile.resolve(rttMs, previous: previousProfile)
                self.directRTT = profile
                guard profile != previousProfile else { return }
            } else {
                func bucket(_ ms: UInt32) -> Int { ms >= 140 ? 2 : (ms >= 65 ? 1 : 0) }
                guard bucket(previousRTT) != bucket(rttMs) else { return }
            }
            self.reconcileLiveStreamParameters()
        }
    }

    func setClientQuality(_ quality: ClientStreamQualityConfig) {
        captureQueue.async { [weak self] in
            guard let self, self.clientQuality != quality else { return }
            let manualChange = self.clientQuality.mode != quality.mode
            self.clientQuality = quality
            let priorEncoder = self.encoderGeneration
            self.reconcileLiveStreamParameters(allowDirectUpgrade: manualChange)
            // Automatic bitrate/fps refreshes are live VT updates. A rebuilt
            // encoder already forces an IDR and has its own static fallback.
            if self.networkTier == .wanDirect && (!manualChange || self.encoderGeneration != priorEncoder) { return }
            if self.activeTransportBudget == nil { self.requestKeyframeOnQueue() }
        }
    }

    private func clearWANTimers() {
        pendingDirectResize?.cancel()
        pendingDirectResize = nil
        pendingKeyframe?.cancel()
        pendingKeyframe = nil
        keyframePolicy = WANKeyframePolicy()
        pendingResize?.cancel()
        pendingResize = nil
        relayResize = RelayResizePolicy()
        wanStatsStart = 0
        wanStatsBytes = 0
        wanStatsFrames = 0
        wanStatsIDRs = 0
    }

    func setRelayBudget(_ budget: RelayStreamBudget?) {
        captureQueue.async { [weak self] in
            guard let self, self.networkTier != .lan else { return }
            // On direct paths the final dimensions also depend on both peers'
            // RTT. Delay grow-only changes once, after combining all limits.
            let immediate = self.networkTier == .wanRelay
                ? self.relayResize.apply(budget, previous: self.relayBudget)
                : budget
            if self.relayResize.pending == nil {
                self.pendingResize?.cancel()
                self.pendingResize = nil
            } else if self.pendingResize == nil {
                let resize = DispatchWorkItem { [weak self] in
                    guard let self, self.networkTier == .wanRelay else { return }
                    self.pendingResize = nil
                    guard let next = self.relayResize.finish() else { return }
                    self.relayBudget = next
                    self.reconcileLiveStreamParameters()
                }
                self.pendingResize = resize
                // The transport already confirmed the low-tier probe. Restore
                // text detail promptly without restarting on every higher tier.
                let recoverDetail = self.clientQuality.mode == .high && (self.relayBudget?.maxLongEdge ?? 0) <= 960
                self.captureQueue.asyncAfter(deadline: .now() + .milliseconds(recoverDetail ? 600 : 2000), execute: resize)
            }
            guard immediate != self.relayBudget else { return }
            let previous = self.relayBudget
            self.relayBudget = immediate
            if (previous == nil) != (immediate == nil) { self.resetRateControl() }
            self.reconcileLiveStreamParameters()
            // A motionless desktop emits no more capture events. Give the
            // encoder a chance to refine the cached image at each higher rate.
            if self.usesOriginalRelayRamp, let previous, let immediate,
               immediate.maxBitrateKbps > previous.maxBitrateKbps, self.lastEncodedPixelBuffer != nil {
                self.scheduleIdleRefinement()
            }
        }
    }

    private func resetRateControl() {
        relayProfile = RelayRTTProfile.resolve(linkRTTMs)
        if networkTier == .wanDirect && directRTT == nil { directRTT = .resolve(linkRTTMs) }
        // With a transport budget, Rust owns the ramp and bitrate backoff. Keep the
        // local controller for uncapped paths and older peers.
        rateControl = CaptureRateControl(isRelay: networkTier == .wanRelay && !isFloatingPopover && activeTransportBudget == nil)
        scheduleRateUpdate()
    }

    private func scheduleRateUpdate() {
        rateUpdate?.cancel()
        rateUpdate = nil
        guard let delay = rateControl.nextDelayMs else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rateUpdate = nil
            self.rateControl.advance()
            self.reconcileLiveStreamParameters()
            self.scheduleRateUpdate()
        }
        rateUpdate = item
        captureQueue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: item)
    }

    func handleCongestion() {
        captureQueue.async { [weak self] in
            guard let self else { return }
            if !self.isFloatingPopover && self.activeTransportBudget == nil {
                let previousLevel = self.congestionLevel
                self.rateControl.recordCongestion()
                if self.congestionLevel != previousLevel {
                    self.reconcileLiveStreamParameters()
                }
                self.scheduleRateUpdate()
            }

            // A new direct budget may have already recreated this encoder.
            // Don't race its first damage frame with another screenshot.
            if self.networkTier != .wanDirect || !self.forceNextKeyframe {
                self.requestKeyframeOnQueue(urgent: self.networkTier == .wanDirect)
            }
        }
    }

    private func reconcileLiveStreamParameters(allowDirectUpgrade: Bool = false) {
        var (encW, encH) = effectiveEncodeDimensions(for: lastTrackedSize)
        let previousEdge = max(expectedCaptureWidth, expectedCaptureHeight)
        if networkTier == .wanDirect, clientQuality.mode != .locked, !allowDirectUpgrade, !isFloatingPopover,
           compressionSession != nil, previousEdge > 0, max(encW, encH) > previousEdge,
           prefersHEVC == activeEncoderRequestedHEVC {
            if pendingDirectResize == nil {
                // Unchanged RTT is not periodically re-sent. Re-evaluate the
                // latest limits on a timer instead of waiting for another event.
                let upgrade = DispatchWorkItem { [weak self] in
                    guard let self, self.networkTier == .wanDirect else { return }
                    self.pendingDirectResize = nil
                    self.reconcileLiveStreamParameters(allowDirectUpgrade: true)
                }
                pendingDirectResize = upgrade
                // Rust has already verified forward progress. Batch adjacent
                // recovery tiers but allow a readable desktop within a second.
                let delay = directDetail ? 900 : 2250
                captureQueue.asyncAfter(deadline: .now() + .milliseconds(delay), execute: upgrade)
            }
            (encW, encH) = (expectedCaptureWidth, expectedCaptureHeight)
        } else {
            pendingDirectResize?.cancel()
            pendingDirectResize = nil
        }
        let effFPS = effectiveTargetFPS(baseFPS: currentFPS, encodedPixels: encW * encH)
        let interval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
        let fpsChanged = currentConfig?.minimumFrameInterval != interval
        if fpsChanged { currentConfig?.minimumFrameInterval = interval }
        // Compare capture dimensions and requested codec. A trimmed menu or a
        // working H.264 fallback must survive a bitrate-only update.
        let dimsOrCodecChanged =
            compressionSession == nil ||
            encW != expectedCaptureWidth ||
            encH != expectedCaptureHeight ||
            prefersHEVCForDimensions(width: encW, height: encH) != activeEncoderRequestedHEVC

        if dimsOrCodecChanged {
            handleDetectedWindowLogicalSize(lastTrackedSize, fps: effFPS, forceReconfigure: true)
        } else {
            if let session = compressionSession, activeEncoderWidth > 0, activeEncoderHeight > 0 {
                applyDynamicBitrateProperties(
                    session: session,
                    width: activeEncoderWidth,
                    height: activeEncoderHeight,
                    fps: effFPS
                )
            }
            if fpsChanged, let stream, let cfg = currentConfig {
                self.applyStreamConfiguration(stream, cfg)
            }
        }
    }

    func setTargetFPS(_ fps: Int) {
        let clamped = max(20, min(60, fps))
        captureQueue.async { [weak self] in
            guard let self, self.currentFPS != clamped else { return }
            self.currentFPS = clamped
            let effFPS = self.effectiveTargetFPS(
                baseFPS: clamped, encodedPixels: self.expectedCaptureWidth * self.expectedCaptureHeight
            )
            guard let stream = self.stream, let cfg = self.currentConfig else { return }
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(effFPS))
            if let session = self.compressionSession, self.activeEncoderWidth > 0, self.activeEncoderHeight > 0 {
                self.applyDynamicBitrateProperties(
                    session: session,
                    width: self.activeEncoderWidth,
                    height: self.activeEncoderHeight,
                    fps: effFPS
                )
            }
            self.applyStreamConfiguration(stream, cfg)
        }
    }

    func applyDynamicBitrateProperties(session: VTCompressionSession, width: Int32, height: Int32, fps: Int) {
        let targetBitrate = computeTargetBitrate(width: width, height: height, fps: fps)
        let burstMultiplier: Double = if isLanUnlimitedActive {
            1.35
        } else if networkTier == .wanRelay {
            1.15
        } else {
            1.6
        }
        // Restore the small keyframe allowance on the Original ramp. Keep
        // explicit viewer limits and every congestion budget as hard peaks.
        let peakCap: Int? = if isLanUnlimitedActive {
            nil
        } else if usesOriginalRelayRamp {
            clientQuality.maxBitrateKbps > 0 ? clientQuality.maxBitrateKbps * 125 : nil
        } else {
            originalRelayBitrate.map { $0 / 8 } ?? activeTransportBudget.map { $0.maxBitrateKbps * 125 }
        }
        let peakBytesPerSec = min(
            max(activeTransportBudget == nil ? 50_000 : 12_500, Int(Double(targetBitrate) / 8.0 * burstMultiplier)),
            peakCap ?? Int.max
        )
        let dataRateLimits = [peakBytesPerSec as CFNumber, 1 as CFNumber] as CFArray
        let fpsStatus = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: fps as CFNumber)
        // Ultra-long GOP: never inject periodic 60s IDR spikes that cause text breathing or waste WAN budget;
        // keyframes are emitted strictly on stream start, encoder resize/codec switch, or explicit client recovery.
        if VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: Int32.max as CFNumber) != noErr {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 100_000 as CFNumber)
        }
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 0.0 as CFNumber)
        let rateStatus = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: targetBitrate as CFNumber)
        let peakStatus = VTSessionSetProperty(session, key: kVTCompressionPropertyKey_DataRateLimits, value: dataRateLimits)
        if fpsStatus != noErr || rateStatus != noErr || peakStatus != noErr {
            OpenUULogger.shared.warn("CAPTURE", "VT limits status fps=\(fpsStatus) average=\(rateStatus) peak=\(peakStatus)")
        }
    }

    func computeTargetBitrate(width: Int32, height: Int32, fps: Int) -> Int {
        targetBitrate(pixels: Int(width) * Int(height), fps: fps)
    }

    private func targetBitrate(pixels: Int, fps: Int) -> Int {
        if isLanUnlimitedActive {
            let fpsScale = 0.75 + 0.25 * (Double(max(60, min(240, fps))) / 60.0)
            var raw = Int(Double(max(1, pixels)) * 6.0 * fpsScale)
            raw = max(16_000_000, min(80_000_000, raw))
            if congestionLevel == 1 {
                raw = Int(Double(raw) * 0.80)
            } else if congestionLevel >= 2 {
                raw = Int(Double(raw) * 0.65)
            }
            return max(12_000_000, raw)
        }
        if !usesOriginalRelayRamp, let bps = originalRelayBitrate { return bps }
        // A lower cadence is intended to spend more bits on each frame.
        // Derive the normal target first, then apply both negotiated limits.
        let bitrateFPS = directDetail && (activeTransportBudget != nil || clientQuality.mode == .locked)
            ? max(fps, min(currentFPS, directProfile.maxFPS)) : fps
        let fpsFactor = 0.25 + 0.75 * (Double(max(20, min(60, bitrateFPS))) / 60.0)
        var bps: Int
        switch networkTier {
        case .lan:
            let base60 = min(16_000_000, max(6_000_000, Int(Double(pixels) * 4.2)))
            bps = max(4_000_000, Int(Double(base60) * fpsFactor))
        case .wanDirect:
            let base45 = min(6_500_000, max(2_400_000, Int(Double(pixels) * 2.1)))
            bps = max(1_800_000, Int(Double(base45) * fpsFactor))
        case .wanRelay:
            if usesOriginalRelayRamp {
                bps = min(4_900_000, max(1_200_000, Int(Double(pixels) * 2.1)))
            } else {
                let perPixel = activeTransportBudget == nil ? 2.1 : 2.25
                bps = min(9_500_000, max(1_500_000, Int(Double(pixels) * perPixel)))
            }
        }

        switch clientQuality.mode {
        case .auto:
            if networkTier == .wanRelay {
                if activeTransportBudget == nil { bps = min(bps, relayProfile.maxAutoBitrate) }
            } else if (networkTier == .wanDirect && directProfile == .reducedBitrate)
                         || (networkTier == .lan && linkRTTMs >= 160) {
                bps = min(bps, 1_800_000)
            }
        case .high, .locked, .lanUnlimited:
            let hiTarget = Int(Double(pixels) * (networkTier == .lan ? 4.2 : 2.3) * fpsFactor)
            let hiCap = switch networkTier {
            case .lan: 16_000_000
            case .wanDirect: 10_000_000
            case .wanRelay: usesOriginalRelayRamp ? 4_900_000 : 9_500_000
            }
            bps = min(hiCap, max(bps, hiTarget))
        case .balanced:
            let bal = max(1_200_000, Int(Double(pixels) * 1.85 * fpsFactor))
            bps = min(bps, min(3_600_000, bal))
        case .smooth:
            let sm = max(750_000, Int(Double(pixels) * 1.25 * fpsFactor))
            bps = min(bps, min(1_750_000, sm))
        case .low:
            let lo = max(450_000, Int(Double(pixels) * 0.90 * fpsFactor))
            bps = min(bps, min(920_000, lo))
        }

        if congestionLevel == 1 {
            bps = Int(Double(bps) * 0.78)
        } else if congestionLevel == 2 {
            bps = Int(Double(bps) * 0.58)
        } else if congestionLevel >= 3 {
            bps = Int(Double(bps) * 0.42)
        }

        if let ramp = rateControl.ramp, networkTier == .wanRelay {
            // Fallback for peers without a transport budget.
            let cap = usesOriginalRelayRamp ? (ramp == .initial ? 1_200_000 : 2_600_000) : ramp.rawValue
            bps = min(bps, cap)
        }

        if clientQuality.maxBitrateKbps > 0 {
            let clientCap = clientQuality.maxBitrateKbps * 1_000
            if usesOriginalRelayRamp { return min(bps, clientCap, originalRelayBitrate ?? Int.max) }
            bps = min(bps, max(activeTransportBudget == nil ? 350_000 : 100_000, clientCap))
        }
        if let budget = activeTransportBudget { return min(bps, budget.maxBitrateKbps * 1_000) }
        return max(networkTier == .wanRelay ? 280_000 : 350_000, bps)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        captureQueue.async { [weak self] in
            guard let self, self.stream === stream else { return }
            self.stream = nil
            let winID = self.targetWindowID
            let desc = error.localizedDescription
            OpenUULogger.shared.warn("CAPTURE", "SCStream stopped win=\(winID) error=\(desc)")
            self.onStreamStopped?(winID, desc)
        }
    }

    deinit {
        invalidateAllEncoders()
    }

    private func invalidateAllEncoders() {
        encoderGeneration &+= 1
        for session in encoderCache.values {
            VTCompressionSessionInvalidate(session)
        }
        encoderCache.removeAll()
        compressionSession = nil
        activeEncoderWidth = 0
        activeEncoderHeight = 0
    }

    @discardableResult
    private func encodeFrame(
        session: VTCompressionSession,
        imageBuffer: CVPixelBuffer,
        presentationTimeStamp: CMTime,
        frameProperties: CFDictionary?,
        refinementSequence: UInt64? = nil
    ) -> OSStatus {
        let generation = encoderGeneration
        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: imageBuffer,
            presentationTimeStamp: presentationTimeStamp,
            duration: .invalid,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            // Do not emit a delayed VT callback after a resize, stop or codec change.
            let wrapped = SendableSampleBuffer(value: sampleBuffer)
            self.captureQueue.async { [weak self] in
                guard let self, self.encoderGeneration == generation,
                      self.stream != nil, !self.streamPaused else { return }
                self.handleEncodedSampleBuffer(wrapped.value, refinementSequence: refinementSequence)
            }
        }
        if status == noErr, frameProperties != nil, coalesceKeyframes {
            keyframePolicy.submitted(at: ProcessInfo.processInfo.systemUptime)
            pendingKeyframe?.cancel()
            pendingKeyframe = nil
        }
        return status
    }

    func setStreamPaused(_ paused: Bool) {
        captureQueue.async { [weak self] in
            guard let self else { return }
            let wasPaused = self.streamPaused
            self.streamPaused = paused
            if paused {
                self.idleRefineWorkItem?.cancel()
                self.idleRefineWorkItem = nil
                self.idleRefinement.reset()
                self.inputProbeWorkItem?.cancel()
                self.inputProbeWorkItem = nil
                self.inputProbeGeneration &+= 1
            } else if wasPaused {
                self.requestKeyframeOnQueue()
            }
        }
    }

    /// Wakes up stale/idle streams after user input: if ScreenCaptureKit does not deliver a fresh
    /// `.complete` frame within 90 ms (e.g. a subtle button/caret/overlay change missed by WindowServer),
    /// captures one on-demand frame and encodes it only if pixels actually changed.
    func notifyUserInput() {
        captureQueue.async { [weak self] in
            guard let self,
                  !self.streamPaused,
                  self.stream != nil,
                  self.currentFilter != nil,
                  self.currentConfig != nil,
                  self.compressionSession != nil else { return }

            self.inputProbeWorkItem?.cancel()
            self.inputProbeGeneration &+= 1
            let probeGen = self.inputProbeGeneration
            let encGen = self.encoderGeneration
            let item = DispatchWorkItem { [weak self] in
                guard let self,
                      !self.streamPaused,
                      self.inputProbeGeneration == probeGen,
                      self.encoderGeneration == encGen,
                      let activeStream = self.stream,
                      let filter = self.currentFilter,
                      let cfg = self.currentConfig else { return }
                self.inputProbeWorkItem = nil
                Task { [weak self] in
                    guard let self,
                          let shotBuffer = try? await SCScreenshotManager.captureSampleBuffer(
                              contentFilter: filter,
                              configuration: cfg
                          ) else { return }
                    let wrapped = SendableSampleBuffer(value: shotBuffer)
                    self.captureQueue.async { [weak self] in
                        guard let self,
                              !self.streamPaused,
                              self.stream === activeStream,
                              self.encoderGeneration == encGen,
                              self.inputProbeGeneration == probeGen,
                              let newImage = CMSampleBufferGetImageBuffer(wrapped.value) else { return }
                        let candidate: CVPixelBuffer
                        if let crop = self.pixelCropRect, let cropped = self.cropBGRAPixelBuffer(newImage, crop: crop) {
                            candidate = cropped
                        } else {
                            candidate = newImage
                        }
                        if let prev = self.lastEncodedPixelBuffer,
                           Self.pixelBuffersEqual(prev, candidate) {
                            return
                        }
                        self.encodeCapturedSampleBuffer(wrapped.value, ignoreIdleStatus: true)
                    }
                }
            }
            self.inputProbeWorkItem = item
            self.captureQueue.asyncAfter(deadline: .now() + .milliseconds(90), execute: item)
        }
    }

    func requestKeyframe() {
        captureQueue.async { [weak self] in
            self?.requestKeyframeOnQueue()
        }
    }

    private func requestKeyframeOnQueue(urgent: Bool = false) {
        guard !streamPaused, stream != nil else { return }
        // A second surface request can arrive before the first IDR has
        // crossed a cellular path. Preserve one retry for an idle screen.
        // New encoders and broken direct reference chains go first.
        if coalesceKeyframes && !urgent && !(networkTier == .wanDirect && forceNextKeyframe) {
            let wait = keyframePolicy.wait(at: ProcessInfo.processInfo.systemUptime, rttMs: linkRTTMs)
            if wait > 0 {
                guard pendingKeyframe == nil else { return }
                let item = DispatchWorkItem { [weak self] in
                    self?.pendingKeyframe = nil
                    self?.requestKeyframeOnQueue()
                }
                pendingKeyframe = item
                captureQueue.asyncAfter(deadline: .now() + wait, execute: item)
                return
            }
        }
        self.forceNextKeyframe = true
        // Static windows and right-click context menus stop emitting SCStream frames once painted (.idle).
        // Immediately re-encode the latest captured buffer as an IDR keyframe so newly attached client surfaces
        // render static menus and dialogs instantaneously without waiting for screen damage!
        if let session = self.compressionSession, let buf = self.lastEncodedPixelBuffer {
            self.forceNextKeyframe = false
            let baseSec = (self.lastEncodedPTS.isValid && self.lastEncodedPTS.timescale > 0)
                ? self.lastEncodedPTS.seconds
                : CFAbsoluteTimeGetCurrent()
            let nextPTS = CMTime(seconds: baseSec + 0.002, preferredTimescale: 1_000_000)
            self.lastEncodedPTS = nextPTS
            let props = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            self.encodeFrame(
                session: session,
                imageBuffer: buf,
                presentationTimeStamp: nextPTS,
                frameProperties: props
            )
            // Follow up static forced IDRs with multi-pass residual refinement so constrained WAN streams
            // sharpen dense static text without waiting for further window damage.
            self.scheduleIdleRefinement()
        } else if let activeStream = self.stream,
                  let filter = self.currentFilter,
                  let cfg = self.currentConfig {
            // No frame has been delivered by SCStream yet (e.g. completely static Image Viewer): capture on demand!
            let generation = encoderGeneration
            Task { [weak self] in
                guard let self,
                      let shotBuffer = try? await SCScreenshotManager.captureSampleBuffer(
                          contentFilter: filter,
                          configuration: cfg
                      ) else { return }
                let wrapped = SendableSampleBuffer(value: shotBuffer)
                self.captureQueue.async { [weak self] in
                    guard let self, self.stream === activeStream, self.encoderGeneration == generation,
                          self.lastEncodedPixelBuffer == nil else { return }
                    self.forceNextKeyframe = true
                    self.encodeCapturedSampleBuffer(wrapped.value, ignoreIdleStatus: true)
                }
            }
        }
    }

    func stopCapture() async {
        let activeStream: SCStream? = captureQueue.sync {
            let cur = self.stream
            self.stream = nil
            self.currentFilter = nil
            self.currentConfig = nil
            self.updatingConfig = false
            self.configDirty = false
            self.rateUpdate?.cancel()
            self.rateUpdate = nil
            self.rateControl = CaptureRateControl(isRelay: false)
            self.clearWANTimers()
            self.directRTT = nil
            self.idleRefineWorkItem?.cancel()
            self.idleRefineWorkItem = nil
            self.idleRefinement.reset()
            self.inputProbeWorkItem?.cancel()
            self.inputProbeWorkItem = nil
            self.inputProbeGeneration &+= 1
            self.lastEncodedPixelBuffer = nil
            self.croppedPixelBuffer = nil
            self.invalidateAllEncoders()
            return cur
        }
        if let activeStream {
            try? await activeStream.stopCapture()
        }
    }

    private func activateEncoder(width: Int32, height: Int32, fps: Int, forceH264: Bool = false) throws {
        let effFPS = effectiveTargetFPS(baseFPS: fps, encodedPixels: Int(width) * Int(height))
        // Always prefer universally-compatible H.264 for compact floating popovers/context menus so small
        // menu dimensions never hit hardware HEVC minimum-dimension quirks on Apple Silicon or mobile decoders.
        let requestedHEVC = prefersHEVCForDimensions(width: Int(width), height: Int(height))
        let wantHEVC = !forceH264 && requestedHEVC
        let codecTag = wantHEVC ? "hevc" : "h264"
        let key = "\(codecTag)-\(width)x\(height)"
        if let cached = encoderCache[key] {
            self.compressionSession = cached
            self.activeEncoderWidth = width
            self.activeEncoderHeight = height
            self.activeEncoderRequestedHEVC = requestedHEVC
            applyDynamicBitrateProperties(session: cached, width: width, height: height, fps: effFPS)
            return
        }

        var session: VTCompressionSession?
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
        ]
        let preferredCodec: CMVideoCodecType = wantHEVC ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264
        var usingHEVC = wantHEVC

        var status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: preferredCodec,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        if status != noErr || session == nil {
            // Graceful fallback to H.264 if HEVC or hardware encoder is unavailable
            usingHEVC = false
            status = VTCompressionSessionCreate(
                allocator: kCFAllocatorDefault,
                width: width,
                height: height,
                codecType: kCMVideoCodecType_H264,
                encoderSpecification: nil,
                imageBufferAttributes: nil,
                compressedDataAllocator: nil,
                outputCallback: nil,
                refcon: nil,
                compressionSessionOut: &session
            )
        }
        guard status == noErr, let session else {
            throw NSError(domain: "OpenUUEncoder", code: Int(status))
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxFrameDelayCount, value: 0 as CFNumber)
        // Explicitly signal canonical sRGB / ITU-R BT.709 colorimetry in H.264/HEVC SPS VUI so client decoders
        // never guess Rec.709 1.96-gamma or BT.601 on desktop UI content.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ColorPrimaries, value: kCVImageBufferColorPrimaries_ITU_R_709_2)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TransferFunction, value: kCVImageBufferTransferFunction_sRGB)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_YCbCrMatrix, value: kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        if usingHEVC {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_HEVC_Main_AutoLevel)
        } else {
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        }
        applyDynamicBitrateProperties(session: session, width: width, height: height, fps: effFPS)
        VTCompressionSessionPrepareToEncodeFrames(session)
        let actualKey = "\(usingHEVC ? "hevc" : "h264")-\(width)x\(height)"
        encoderCache[actualKey] = session
        self.compressionSession = session
        self.activeEncoderWidth = width
        self.activeEncoderHeight = height
        self.activeEncoderRequestedHEVC = requestedHEVC
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, self.stream === stream else { return }
        encodeCapturedSampleBuffer(sampleBuffer, ignoreIdleStatus: false)
    }

    private func encodeCapturedSampleBuffer(_ sampleBuffer: CMSampleBuffer, ignoreIdleStatus: Bool) {
        guard !streamPaused else { return }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              compressionSession != nil else {
            return
        }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]

        // Skip idle/unchanged frames (unless a keyframe was explicitly requested) to save CPU & LAN bandwidth.
        if !ignoreIdleStatus,
           !forceNextKeyframe,
           let statusRaw = attachments?.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status == .idle {
            return
        }

        // Briefly skip old-size frames right after a live capture reconfiguration,
        // but NEVER drop indefinitely on 1x external monitors where SCStream delivers native 1x buffers!
        if resizeDropBudget > 0 && expectedCaptureWidth > 0 && expectedCaptureHeight > 0 {
            let bufW = CVPixelBufferGetWidth(imageBuffer)
            let bufH = CVPixelBufferGetHeight(imageBuffer)
            if abs(bufW - expectedCaptureWidth) > 2 || abs(bufH - expectedCaptureHeight) > 2 {
                resizeDropBudget -= 1
                return
            }
            resizeDropBudget = 0
        }

        // Skip 100% transparent empty popover shells (e.g. WeChat's idle `layer = 3` placeholder overlay whose
        // `kCGWindowAlpha` is 1.0 in WindowServer metadata while every BGRA pixel has `alpha == 0`), preventing
        // a blank `50×50` floating proxy window from spawning on the Client and intercepting clicks!
        if isFloatingPopover && !isNativeMenuPopover && !Self.hasVisibleBGRAPixels(imageBuffer) {
            return
        }

        // On the first frame of a custom floating popover (e.g. WeChat emoji picker / sticker preview / search dropdown),
        // auto-detect transparent custom-shadow padding via the BGRA alpha channel and crop directly!
        if isFloatingPopover && !hasDetectedAlphaTrim {
            hasDetectedAlphaTrim = true
            detectAndTrimTransparentShadowMargin(imageBuffer)
        }

        let bufferToEncode: CVPixelBuffer
        if let crop = pixelCropRect, let cropped = cropBGRAPixelBuffer(imageBuffer, crop: crop) {
            bufferToEncode = cropped
        } else {
            bufferToEncode = imageBuffer
        }
        Self.tagBufferWithCanonicalSRGB(bufferToEncode)

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        self.inputProbeWorkItem?.cancel()
        self.inputProbeWorkItem = nil
        self.inputProbeGeneration &+= 1
        self.lastEncodedPixelBuffer = bufferToEncode
        self.lastEncodedPTS = pts
        let wasFirstFrame = (self.encodedFrameCount == 0)
        self.encodedFrameCount += 1

        guard var activeSession = compressionSession else { return }
        let wasForcedKeyframe = forceNextKeyframe
        var frameProps: CFDictionary?
        if forceNextKeyframe {
            forceNextKeyframe = false
            frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
        }
        let encodeStatus = encodeFrame(
            session: activeSession,
            imageBuffer: bufferToEncode,
            presentationTimeStamp: pts,
            frameProperties: frameProps
        )
        if encodeStatus != noErr {
            let fallbackW = max(128, activeEncoderWidth > 0 ? activeEncoderWidth : Int32(CVPixelBufferGetWidth(bufferToEncode) & ~1))
            let fallbackH = max(128, activeEncoderHeight > 0 ? activeEncoderHeight : Int32(CVPixelBufferGetHeight(bufferToEncode) & ~1))
            invalidateAllEncoders()
            if (try? activateEncoder(width: fallbackW, height: fallbackH, fps: currentFPS, forceH264: true)) != nil,
               let retrySession = compressionSession {
                activeSession = retrySession
                let retryProps = (wasForcedKeyframe || wasFirstFrame)
                    ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary)
                    : nil
                encodeFrame(
                    session: activeSession,
                    imageBuffer: bufferToEncode,
                    presentationTimeStamp: pts,
                    frameProperties: retryProps
                )
            }
        }

        // For static floating popovers/context menus, proactively echo a second frame shortly after Frame #1
        // so mobile decoders with 1-frame DPB latency or async Surface creation always render immediately.
        if isFloatingPopover && wasFirstFrame {
            captureQueue.asyncAfter(deadline: .now() + .milliseconds(75)) { [weak self] in
                guard let self, self.encodedFrameCount == 1 else { return }
                self.requestKeyframe()
            }
        }

        // Converge high-frequency text residuals across up to 6 delta passes after motion/scrolling stops.
        scheduleIdleRefinement()
    }

    private func scheduleIdleRefinement() {
        idleRefineWorkItem?.cancel()
        idleRefineWorkItem = nil
        let frameInterval = currentConfig?.minimumFrameInterval.seconds ?? 0
        guard let delay = idleRefinementDelay(frameInterval: frameInterval) else {
            idleRefinement.reset()
            return
        }
        let seq = idleRefinement.armForFreshFrame()
        scheduleIdleRefinementPass(sequence: seq, delay: delay)
    }

    private func scheduleIdleRefinementPass(sequence: UInt64, delay: TimeInterval) {
        let generation = encoderGeneration
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.streamPaused, self.encoderGeneration == generation else { return }
            let frameInterval = self.currentConfig?.minimumFrameInterval.seconds ?? 0
            guard self.idleRefinementDelay(frameInterval: frameInterval) != nil,
                  let session = self.compressionSession,
                  let buf = self.lastEncodedPixelBuffer,
                  self.idleRefinement.takePass(for: sequence) else {
                return
            }
            let baseSec = (self.lastEncodedPTS.isValid && self.lastEncodedPTS.timescale > 0)
                ? self.lastEncodedPTS.seconds
                : CFAbsoluteTimeGetCurrent()
            let stepSec = max(0.016, frameInterval > 0 ? frameInterval : 0.033)
            let nextPTS = CMTime(seconds: baseSec + stepSec, preferredTimescale: 1_000_000)
            self.lastEncodedPTS = nextPTS
            self.encodeFrame(
                session: session,
                imageBuffer: buf,
                presentationTimeStamp: nextPTS,
                frameProperties: nil,
                refinementSequence: sequence
            )
        }
        idleRefineWorkItem = item
        captureQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    static func pixelBuffersEqual(_ lhs: CVPixelBuffer, _ rhs: CVPixelBuffer) -> Bool {
        let fmt = CVPixelBufferGetPixelFormatType(lhs)
        guard fmt == CVPixelBufferGetPixelFormatType(rhs),
              CVPixelBufferGetWidth(lhs) == CVPixelBufferGetWidth(rhs),
              CVPixelBufferGetHeight(lhs) == CVPixelBufferGetHeight(rhs) else {
            return false
        }
        let planes = CVPixelBufferGetPlaneCount(lhs)
        guard planes == CVPixelBufferGetPlaneCount(rhs) else { return false }

        CVPixelBufferLockBaseAddress(lhs, .readOnly)
        CVPixelBufferLockBaseAddress(rhs, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(rhs, .readOnly)
            CVPixelBufferUnlockBaseAddress(lhs, .readOnly)
        }

        if planes == 0 {
            guard fmt == kCVPixelFormatType_32BGRA,
                  let lBase = CVPixelBufferGetBaseAddress(lhs),
                  let rBase = CVPixelBufferGetBaseAddress(rhs) else {
                return false
            }
            let h = CVPixelBufferGetHeight(lhs)
            let rowBytes = CVPixelBufferGetWidth(lhs) * 4
            let lStride = CVPixelBufferGetBytesPerRow(lhs)
            let rStride = CVPixelBufferGetBytesPerRow(rhs)
            guard rowBytes <= lStride, rowBytes <= rStride else { return false }
            for y in 0..<h {
                if memcmp(lBase.advanced(by: y * lStride), rBase.advanced(by: y * rStride), rowBytes) != 0 {
                    return false
                }
            }
            return true
        }

        guard fmt == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
              fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            return false
        }
        for plane in 0..<planes {
            guard let lBase = CVPixelBufferGetBaseAddressOfPlane(lhs, plane),
                  let rBase = CVPixelBufferGetBaseAddressOfPlane(rhs, plane) else {
                return false
            }
            let h = CVPixelBufferGetHeightOfPlane(lhs, plane)
            guard h == CVPixelBufferGetHeightOfPlane(rhs, plane) else { return false }
            let bytesPerPixel = plane == 0 ? 1 : 2
            let rowBytes = CVPixelBufferGetWidthOfPlane(lhs, plane) * bytesPerPixel
            let lStride = CVPixelBufferGetBytesPerRowOfPlane(lhs, plane)
            let rStride = CVPixelBufferGetBytesPerRowOfPlane(rhs, plane)
            guard rowBytes <= lStride, rowBytes <= rStride else { return false }
            for y in 0..<h {
                if memcmp(lBase.advanced(by: y * lStride), rBase.advanced(by: y * rStride), rowBytes) != 0 {
                    return false
                }
            }
        }
        return true
    }

    private static func hasVisibleBGRAPixels(_ pixelBuffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return true
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return true }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard w > 0, h > 0 else { return false }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let stepX = max(1, w / 16)
        let stepY = max(1, h / 12)
        var y = stepY / 2
        while y < h {
            let row = y * bpr
            var x = stepX / 2
            while x < w {
                if ptr[row + x * 4 + 3] >= 16 {
                    return true
                }
                x += stepX
            }
            y += stepY
        }
        return false
    }

    private func detectAndTrimTransparentShadowMargin(_ pixelBuffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA else {
            return
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return }
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
        guard w > 40, h > 28 else { return }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        // Use alphaThreshold = 64 so transparent/soft-shadow outer margins (`alpha == 0..60`) are cleanly trimmed,
        // while semi-transparent vibrancy menus (`alpha ~ 170..230`) are never falsely cropped!
        let alphaThreshold: UInt8 = 64
        let midY = h / 2
        let midX = w / 2

        func alphaAt(_ x: Int, _ y: Int) -> UInt8 {
            ptr[y * bpr + x * 4 + 3]
        }

        var leftPx = 0
        while leftPx < w / 3 && alphaAt(leftPx, midY) < alphaThreshold { leftPx += 1 }
        var rightPx = 0
        while rightPx < w / 3 && alphaAt(w - 1 - rightPx, midY) < alphaThreshold { rightPx += 1 }
        var topPx = 0
        while topPx < h / 3 && alphaAt(midX, topPx) < alphaThreshold { topPx += 1 }
        var bottomPx = 0
        while bottomPx < h / 3 && alphaAt(midX, h - 1 - bottomPx) < alphaThreshold { bottomPx += 1 }

        // If there is NO custom outer shadow margin (`< 4px`) AND the interior is translucent (`alpha < 245`),
        // this popover uses macOS `CABackdropLayer` / `NSVisualEffectView` vibrancy — switch `shouldBeOpaque = true`
        // so ScreenCaptureKit composites an opaque system material backdrop!
        if max(leftPx, rightPx, topPx, bottomPx) < 4 {
            if alphaAt(midX, midY) < 245, let stream = self.stream, let cfg = self.currentConfig {
                if #available(macOS 14.0, *), !cfg.shouldBeOpaque {
                    cfg.shouldBeOpaque = true
                    self.forceNextKeyframe = true
                    self.applyStreamConfiguration(stream, cfg)
                }
            }
            return
        }

        let cropW = (w - leftPx - rightPx) & ~1
        let cropH = (h - topPx - bottomPx) & ~1
        guard cropW >= 40, cropH >= 24 else { return }

        // Compute true buffer-to-logical ratio directly from `w x h` vs `lastTrackedSize` so 1x and 2x monitors both match!
        let scaleX = lastTrackedSize.width > 1 ? (CGFloat(w) / lastTrackedSize.width) : max(1.0, captureScaleFactor)
        let scaleY = lastTrackedSize.height > 1 ? (CGFloat(h) / lastTrackedSize.height) : max(1.0, captureScaleFactor)
        let croppedLogicalW = CGFloat(cropW) / max(1.0, scaleX)
        let croppedLogicalH = CGFloat(cropH) / max(1.0, scaleY)

        self.pixelCropRect = (x: leftPx, y: topPx, w: cropW, h: cropH)
        self.encodedWidth = UInt16(max(2, Int(croppedLogicalW * 2.0) & ~1))
        self.encodedHeight = UInt16(max(2, Int(croppedLogicalH * 2.0) & ~1))
        self.forceNextKeyframe = true

        onContentInsetDetected?(
            targetWindowID,
            CGPoint(x: CGFloat(leftPx) / max(1.0, scaleX), y: CGFloat(topPx) / max(1.0, scaleY)),
            CGSize(width: croppedLogicalW, height: croppedLogicalH)
        )

        let (encW, encH) = normalizedEncodeDimensions(width: cropW, height: cropH, isPopover: true)
        invalidateAllEncoders()
        try? activateEncoder(width: Int32(encW), height: Int32(encH), fps: currentFPS)
    }

    private func cropBGRAPixelBuffer(_ src: CVPixelBuffer, crop: (x: Int, y: Int, w: Int, h: Int)) -> CVPixelBuffer? {
        guard CVPixelBufferGetPixelFormatType(src) == kCVPixelFormatType_32BGRA else { return nil }
        let srcW = CVPixelBufferGetWidth(src)
        let srcH = CVPixelBufferGetHeight(src)
        guard crop.x + crop.w <= srcW, crop.y + crop.h <= srcH else { return nil }

        if croppedPixelBuffer == nil ||
            CVPixelBufferGetWidth(croppedPixelBuffer!) != crop.w ||
            CVPixelBufferGetHeight(croppedPixelBuffer!) != crop.h {
            var newBuf: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
            ]
            CVPixelBufferCreate(
                kCFAllocatorDefault,
                crop.w,
                crop.h,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &newBuf
            )
            croppedPixelBuffer = newBuf
        }
        guard let dst = croppedPixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        guard let srcBase = CVPixelBufferGetBaseAddress(src),
              let dstBase = CVPixelBufferGetBaseAddress(dst) else { return nil }

        let srcBPR = CVPixelBufferGetBytesPerRow(src)
        let dstBPR = CVPixelBufferGetBytesPerRow(dst)
        let rowBytes = crop.w * 4
        for row in 0..<crop.h {
            let srcPtr = srcBase.advanced(by: (crop.y + row) * srcBPR + crop.x * 4)
            let dstPtr = dstBase.advanced(by: row * dstBPR)
            memcpy(dstPtr, srcPtr, rowBytes)
        }
        CVBufferPropagateAttachments(src, dst)
        return dst
    }

    private static let sRGBColorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB)

    private static func applyCanonicalSRGBStreamConfig(_ config: SCStreamConfiguration, isBGRA: Bool) {
        config.colorSpaceName = CGColorSpace.sRGB
        if !isBGRA {
            config.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        }
    }

    private static func tagBufferWithCanonicalSRGB(_ pixelBuffer: CVPixelBuffer) {
        let isBGRA = CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            kCVImageBufferColorPrimaries_ITU_R_709_2,
            .shouldPropagate
        )
        CVBufferSetAttachment(
            pixelBuffer,
            kCVImageBufferTransferFunctionKey,
            kCVImageBufferTransferFunction_sRGB,
            .shouldPropagate
        )
        if isBGRA {
            if let cs = sRGBColorSpace {
                CVBufferSetAttachment(pixelBuffer, kCVImageBufferCGColorSpaceKey, cs, .shouldPropagate)
            }
        } else {
            CVBufferSetAttachment(
                pixelBuffer,
                kCVImageBufferYCbCrMatrixKey,
                kCVImageBufferYCbCrMatrix_ITU_R_709_2,
                .shouldPropagate
            )
        }
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer, refinementSequence: UInt64? = nil) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var isKeyframe = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        var annexB = Data()
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]
        let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer)
        let isHEVC = formatDesc.map { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC } ?? false

        // Prepend VPS/SPS/PPS (HEVC) or SPS/PPS (H.264) on keyframes so any freshly connected client can decode immediately.
        if isKeyframe, let formatDesc {
            var paramCount: Int = 0
            if isHEVC {
                CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: 0,
                    parameterSetPointerOut: nil,
                    parameterSetSizeOut: nil,
                    parameterSetCountOut: &paramCount,
                    nalUnitHeaderLengthOut: nil
                )
                for idx in 0..<paramCount {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    if CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: idx,
                        parameterSetPointerOut: &ptr,
                        parameterSetSizeOut: &size,
                        parameterSetCountOut: nil,
                        nalUnitHeaderLengthOut: nil
                    ) == noErr, let ptr {
                        annexB.append(contentsOf: startCode)
                        annexB.append(ptr, count: size)
                    }
                }
            } else {
                CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    formatDesc,
                    parameterSetIndex: 0,
                    parameterSetPointerOut: nil,
                    parameterSetSizeOut: nil,
                    parameterSetCountOut: &paramCount,
                    nalUnitHeaderLengthOut: nil
                )
                for idx in 0..<paramCount {
                    var ptr: UnsafePointer<UInt8>?
                    var size: Int = 0
                    if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                        formatDesc,
                        parameterSetIndex: idx,
                        parameterSetPointerOut: &ptr,
                        parameterSetSizeOut: &size,
                        parameterSetCountOut: nil,
                        nalUnitHeaderLengthOut: nil
                    ) == noErr, let ptr {
                        annexB.append(contentsOf: startCode)
                        annexB.append(ptr, count: size)
                    }
                }
            }
        }

        // Convert AVCC/HVCC length-prefixed NALUs into Annex-B stream.
        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        ) == kCMBlockBufferNoErr, let dataPointer else { return }

        annexB.reserveCapacity(annexB.count + totalLength + 32)
        var offset = 0
        while offset + 4 <= totalLength {
            var naluLenBE: UInt32 = 0
            memcpy(&naluLenBE, dataPointer.advanced(by: offset), 4)
            let naluLen = Int(UInt32(bigEndian: naluLenBE))
            offset += 4
            guard naluLen > 0, offset + naluLen <= totalLength else { break }
            annexB.append(contentsOf: startCode)
            dataPointer.advanced(by: offset).withMemoryRebound(to: UInt8.self, capacity: naluLen) { u8Ptr in
                annexB.append(u8Ptr, count: naluLen)
            }
            offset += naluLen
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsUS = pts.isValid && pts.timescale > 0 ? UInt64(max(0, pts.seconds * 1_000_000)) : 0
        let flags: UInt8 = isKeyframe ? 0x01 : 0x00
        let wireCodec: UInt8 = isHEVC ? 2 : 1
        if networkTier != .lan, !isFloatingPopover, let formatDesc {
            let path = networkTier == .wanRelay ? "relay" : "wan_direct"
            let now = ProcessInfo.processInfo.systemUptime
            let size = CMVideoFormatDescriptionGetDimensions(formatDesc)
            if isKeyframe {
                let fps = effectiveTargetFPS(baseFPS: currentFPS, encodedPixels: Int(size.width) * Int(size.height))
                let kbps = computeTargetBitrate(width: size.width, height: size.height, fps: fps) / 1000
                OpenUULogger.shared.info("CAPTURE", "\(path) IDR encoded=\(size.width)x\(size.height) fps_cap=\(fps) target_kbps=\(kbps) bytes=\(annexB.count) rtt_ms=\(linkRTTMs) quality=\(clientQuality.mode)")
            }
            if wanStatsStart == 0 { wanStatsStart = now }
            wanStatsFrames += 1
            wanStatsBytes += annexB.count
            if isKeyframe { wanStatsIDRs += 1 }
            let duration = now - wanStatsStart
            if duration >= 5 {
                let fps = Int((Double(wanStatsFrames) / duration).rounded())
                let kbps = Int(Double(wanStatsBytes) * 0.008 / duration)
                let cap = effectiveTargetFPS(baseFPS: currentFPS, encodedPixels: Int(size.width) * Int(size.height))
                let target = computeTargetBitrate(width: size.width, height: size.height, fps: cap) / 1000
                let budgetField = networkTier == .wanRelay ? "relay_cap_kbps" : "direct_cap_kbps"
                OpenUULogger.shared.info("CAPTURE", "\(path) encoded=\(size.width)x\(size.height) fps=\(fps) kbps=\(kbps) idr_count=\(wanStatsIDRs) interval_ms=\(Int(duration * 1000)) quality=\(clientQuality.mode) fps_cap=\(cap) target_kbps=\(target) \(budgetField)=\(activeTransportBudget?.maxBitrateKbps ?? 0) rtt_ms=\(linkRTTMs) congestion=\(congestionLevel)")
                wanStatsStart = now
                wanStatsFrames = 0
                wanStatsBytes = 0
                wanStatsIDRs = 0
            }
        }
        onEncodedFrame?(wireCodec, flags, targetWindowID, ptsUS, encodedWidth, encodedHeight, annexB)

        if let seq = refinementSequence, !isKeyframe {
            let frameInterval = currentConfig?.minimumFrameInterval.seconds ?? 0
            if idleRefinementDelay(frameInterval: frameInterval) != nil,
               idleRefinement.shouldScheduleNextPass(for: seq, encodedBytes: annexB.count) {
                scheduleIdleRefinementPass(
                    sequence: seq,
                    delay: IdleRefinementState.followUpDelay(frameInterval: frameInterval)
                )
            }
        }
    }
}
