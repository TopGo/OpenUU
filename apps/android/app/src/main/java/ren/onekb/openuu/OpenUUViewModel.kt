package ren.onekb.openuu

import android.app.Application
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.net.Network
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.OpenableColumns
import android.util.Base64
import android.util.Log
import android.view.Surface
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicReference

enum class MainTab(private val labelKey: String) {
    CONNECT("tab.connect"),
    DEVICES("tab.devices"),
    REMOTE("tab.remote"),
    SETTINGS("tab.settings");

    val label: String get() = L10n.t(labelKey)
}

private data class E2EConfig(
    val target: String,
    val pin: String,
    val appBundleId: String,
    val autoTest: Boolean,
    var openedApp: Boolean = false,
    var autoTestSent: Boolean = false
)

class OpenUUViewModel(application: Application) : AndroidViewModel(application), NativeCallbackListener {

    private companion object {
        const val TAG = "OpenUUVM"
        const val E2E_TAG = "OpenUUE2E"
        const val MAX_LOGS = 200
    }

    private val appContext = application.applicationContext
    private val deviceBookRepo = DeviceBookRepository(appContext.filesDir)
    private val clipboardManager: ClipboardManager? = runCatching {
        appContext.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
    }.getOrNull()
    private var multicastLock: WifiManager.MulticastLock? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    @Volatile
    private var lastObservedNetworkHandle: Long = -1L
    private var nsdManager: NsdManager? = null
    private var nsdDiscoveryListener: NsdManager.DiscoveryListener? = null
    private val nsdResolveQueue = Channel<NsdServiceInfo>(Channel.UNLIMITED)
    private val nsdPeersMap = ConcurrentHashMap<String, DiscoveredPeer>()
    private val rustPeersRef = AtomicReference<List<DiscoveredPeer>>(emptyList())

    @Volatile
    private var runtimeHandle: Long = 0L

    @Volatile
    private var activeWindowIdAtomic: Int = 0

    @Volatile
    private var dragTargetWindowId: Int = 0

    @Volatile
    private var dragTargetRelX: Float = 0f

    @Volatile
    private var dragTargetRelY: Float = 0f

    @Volatile
    private var e2eConfig: E2EConfig? = null

    private var lastSyncedClipHash: String = ""
    private var controllerResumed = false
    private var pendingFileSession: ConnectionPhase.Connected? = null

    fun setControllerResumed(resumed: Boolean) {
        controllerResumed = resumed
    }

    private fun activeController(): Boolean =
        controllerResumed && _connectionPhase.value.isConnected && _selectedTab.value == MainTab.REMOTE

    fun prepareFilePicker(): Boolean {
        if (!activeController()) return false
        pendingFileSession = _connectionPhase.value as? ConnectionPhase.Connected
        return pendingFileSession != null
    }

    private class BufferedVideoPacket(
        val codec: Int,
        val flags: Int,
        val timestampUs: Long,
        val width: Int,
        val height: Int,
        val data: ByteArray
    )

    private val popoverDecoders = ConcurrentHashMap<Int, VideoDecoderSurface>()
    private val pendingFramesLock = Any()
    private val pendingWindowFrames = LinkedHashMap<Int, ArrayList<BufferedVideoPacket>>()
    @Volatile
    private var userPausedAtLauncher: Boolean = false
    private val knownNormalWindowIds = LinkedHashSet<Int>()
    private var hadPriorTopology: Boolean = false
    private val windowHistory = ArrayDeque<Int>()
    private var windowNoticeSeq: Long = 0L

    private val _selectedTab = MutableStateFlow(MainTab.CONNECT)
    val selectedTab: StateFlow<MainTab> = _selectedTab.asStateFlow()

    private val _connectionPhase = MutableStateFlow<ConnectionPhase>(ConnectionPhase.Idle)
    val connectionPhase: StateFlow<ConnectionPhase> = _connectionPhase.asStateFlow()

    private val _statusMessage = MutableStateFlow(L10n.t("vm.disconnected"))
    val statusMessage: StateFlow<String> = _statusMessage.asStateFlow()

    val appLanguage: StateFlow<AppLanguage> = L10n.selectionFlow

    private val _linkMode = MutableStateFlow("")
    val linkMode: StateFlow<String> = _linkMode.asStateFlow()

    private val _linkRttMs = MutableStateFlow(0)
    val linkRttMs: StateFlow<Int> = _linkRttMs.asStateFlow()

    private val _linkBadge = MutableStateFlow("")
    val linkBadge: StateFlow<String> = _linkBadge.asStateFlow()
    private val routeOptimization = RouteOptimization(viewModelScope)
    internal val routeNotice = routeOptimization.notice

    private val _discoveredPeers = MutableStateFlow<List<DiscoveredPeer>>(emptyList())
    val discoveredPeers: StateFlow<List<DiscoveredPeer>> = _discoveredPeers.asStateFlow()

    private val _identity = MutableStateFlow(IdentitySnapshot())
    val identity: StateFlow<IdentitySnapshot> = _identity.asStateFlow()

    private val _deviceBook = MutableStateFlow<List<DeviceBookEntry>>(emptyList())
    val deviceBook: StateFlow<List<DeviceBookEntry>> = _deviceBook.asStateFlow()

    private val _probeResults = MutableStateFlow<Map<String, DeviceProbeResult>>(emptyMap())
    val probeResults: StateFlow<Map<String, DeviceProbeResult>> = _probeResults.asStateFlow()

    private val _remoteApps = MutableStateFlow<List<RemoteAppSummary>>(emptyList())
    val remoteApps: StateFlow<List<RemoteAppSummary>> = _remoteApps.asStateFlow()

    private val _appIcons = MutableStateFlow<Map<String, ImageBitmap>>(emptyMap())
    val appIcons: StateFlow<Map<String, ImageBitmap>> = _appIcons.asStateFlow()

    private val _remoteWindows = MutableStateFlow<List<WindowTopologyItem>>(emptyList())
    val remoteWindows: StateFlow<List<WindowTopologyItem>> = _remoteWindows.asStateFlow()

    private val _normalWindows = MutableStateFlow<List<WindowTopologyItem>>(emptyList())
    val normalWindows: StateFlow<List<WindowTopologyItem>> = _normalWindows.asStateFlow()

    private val _activePopovers = MutableStateFlow<List<WindowTopologyItem>>(emptyList())
    val activePopovers: StateFlow<List<WindowTopologyItem>> = _activePopovers.asStateFlow()

    private val _popoverReadyIds = MutableStateFlow<Set<Int>>(emptySet())
    val popoverReadyIds: StateFlow<Set<Int>> = _popoverReadyIds.asStateFlow()

    private val _selectedWindowId = MutableStateFlow(0)
    val selectedWindowId: StateFlow<Int> = _selectedWindowId.asStateFlow()

    private val _windowSwitchNotice = MutableStateFlow<String?>(null)
    val windowSwitchNotice: StateFlow<String?> = _windowSwitchNotice.asStateFlow()

    private val _proactiveTabRevealTick = MutableStateFlow(0L)
    val proactiveTabRevealTick: StateFlow<Long> = _proactiveTabRevealTick.asStateFlow()

    private val _pinLandscapeTabBar = MutableStateFlow(false)
    val pinLandscapeTabBar: StateFlow<Boolean> = _pinLandscapeTabBar.asStateFlow()

    private val _showAppLauncher = MutableStateFlow(true)
    val showAppLauncher: StateFlow<Boolean> = _showAppLauncher.asStateFlow()

    private val _showDebugHud = MutableStateFlow(false)
    val showDebugHud: StateFlow<Boolean> = _showDebugHud.asStateFlow()

    private val audioPrefs = appContext.getSharedPreferences("openuu_audio_prefs", Context.MODE_PRIVATE)
    private val audioPlayer = AudioStreamPlayer()

    private val _remoteAudioEnabled = MutableStateFlow(audioPrefs.getBoolean("remote_audio_enabled", true))
    val remoteAudioEnabled: StateFlow<Boolean> = _remoteAudioEnabled.asStateFlow()

    private val _muteHostAudio = MutableStateFlow(audioPrefs.getBoolean("mute_host_audio", true))
    val muteHostAudio: StateFlow<Boolean> = _muteHostAudio.asStateFlow()

    private val _touchMode = MutableStateFlow(
        TouchMode.fromPref(audioPrefs.getString("default_touch_mode", TouchMode.SNUG_TOUCH.prefValue))
    )
    val touchMode: StateFlow<TouchMode> = _touchMode.asStateFlow()

    private val _windowLayoutMode = MutableStateFlow(
        RemoteWindowLayoutMode.fromPref(audioPrefs.getString("window_layout_mode", RemoteWindowLayoutMode.SNUG_ADAPTIVE.prefValue))
    )
    val windowLayoutMode: StateFlow<RemoteWindowLayoutMode> = _windowLayoutMode.asStateFlow()

    private val _windowDensityPercent = MutableStateFlow(
        audioPrefs.getInt("window_density_pct", 100).coerceIn(75, 150)
    )
    val windowDensityPercent: StateFlow<Int> = _windowDensityPercent.asStateFlow()

    private val _heightOverflowPolicy = MutableStateFlow(
        MobileHeightOverflowPolicy.fromCode(audioPrefs.getInt("height_overflow_policy", 0))
    )
    val heightOverflowPolicy: StateFlow<MobileHeightOverflowPolicy> = _heightOverflowPolicy.asStateFlow()

    private val _deferRestoreUntilDisconnect = MutableStateFlow(
        audioPrefs.getBoolean("defer_restore_until_disconnect", false)
    )
    val deferRestoreUntilDisconnect: StateFlow<Boolean> = _deferRestoreUntilDisconnect.asStateFlow()

    private val _followOrientationResize = MutableStateFlow(
        audioPrefs.getBoolean("follow_orientation_resize", true)
    )
    val followOrientationResize: StateFlow<Boolean> = _followOrientationResize.asStateFlow()

    private val _disconnectGracePreset = MutableStateFlow(
        MobileDisconnectGracePreset.fromSeconds(audioPrefs.getInt("disconnect_grace_secs", 15))
    )
    val disconnectGracePreset: StateFlow<MobileDisconnectGracePreset> = _disconnectGracePreset.asStateFlow()

    private val _layoutExcludedBundleIds = MutableStateFlow<List<String>>(
        audioPrefs.getString("layout_excluded_apps", "")
            ?.split("|")
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            ?: emptyList()
    )
    val layoutExcludedBundleIds: StateFlow<List<String>> = _layoutExcludedBundleIds.asStateFlow()

    private val _remotePeerOs = MutableStateFlow("")
    val remotePeerOs: StateFlow<String> = _remotePeerOs.asStateFlow()

    private val _densityPreset = MutableStateFlow(
        MobileDensityPreset.fromPref(audioPrefs.getString("mobile_density_preset", MobileDensityPreset.AUTO.prefValue))
    )
    val densityPreset: StateFlow<MobileDensityPreset> = _densityPreset.asStateFlow()

    private val _appLibraryTab = MutableStateFlow(RemoteAppLibraryTab.RUNNING)
    val appLibraryTab: StateFlow<RemoteAppLibraryTab> = _appLibraryTab.asStateFlow()

    private val _hasLoadedInstalledApps = MutableStateFlow(false)
    val hasLoadedInstalledApps: StateFlow<Boolean> = _hasLoadedInstalledApps.asStateFlow()

    private val _pinnedAppBundleIds = MutableStateFlow<List<String>>(
        audioPrefs.getString("pinned_remote_apps", "")
            ?.split("|")
            ?.map { it.trim() }
            ?.filter { it.isNotEmpty() }
            ?: emptyList()
    )
    val pinnedAppBundleIds: StateFlow<List<String>> = _pinnedAppBundleIds.asStateFlow()

    private val _currentFontZoomOffset = MutableStateFlow(0)
    val currentFontZoomOffset: StateFlow<Int> = _currentFontZoomOffset.asStateFlow()

    private var userOverrodeTouchModeInSession: Boolean = false
    private var stablePortraitCanvasW: Float = 0f
    private var stablePortraitCanvasH: Float = 0f
    private var stableLandscapeCanvasW: Float = 0f
    private var stableLandscapeCanvasH: Float = 0f
    private var activeCanvasIsLandscape: Boolean = false
    private var lastCanvasDensityScale: Float = 2.75f
    private var lastCanvasIsTablet: Boolean = false
    private var lastSentViewportKey: String = ""
    private var pendingFullDesktopSelect: Boolean = false

    private val _manualFullscreen = MutableStateFlow(false)
    val manualFullscreen: StateFlow<Boolean> = _manualFullscreen.asStateFlow()

    private val _videoFitMode = MutableStateFlow(VideoFitMode.FIT)
    val videoFitMode: StateFlow<VideoFitMode> = _videoFitMode.asStateFlow()

    private val _streamQualityPreset = MutableStateFlow(
        StreamQualityPreset.fromPref(audioPrefs.getString("stream_quality_preset", "auto"))
    )
    val streamQualityPreset: StateFlow<StreamQualityPreset> = _streamQualityPreset.asStateFlow()
    private var lastSentStreamQuality: ResolvedStreamQuality? = null
    private var lastQualityLink = ""

    private val _cursorPos = MutableStateFlow(Offset(0.5f, 0.5f))
    val cursorPos: StateFlow<Offset> = _cursorPos.asStateFlow()

    private val _cursorKind = MutableStateFlow("arrow")
    val cursorKind: StateFlow<String> = _cursorKind.asStateFlow()

    private val _stickyModifiers = MutableStateFlow(0)
    val stickyModifiers: StateFlow<Int> = _stickyModifiers.asStateFlow()

    private val _videoTelemetry = MutableStateFlow(VideoTelemetry())
    val videoTelemetry: StateFlow<VideoTelemetry> = _videoTelemetry.asStateFlow()

    private val _notificationBanner = MutableStateFlow<RemoteNotificationBanner?>(null)
    val notificationBanner: StateFlow<RemoteNotificationBanner?> = _notificationBanner.asStateFlow()

    private val _logs = MutableStateFlow<List<String>>(emptyList())
    val logs: StateFlow<List<String>> = _logs.asStateFlow()

    private val hostPrefs = appContext.getSharedPreferences("openuu_host_prefs", Context.MODE_PRIVATE)
    private val _tailscaleMode = MutableStateFlow(hostPrefs.getInt("tailscale_mode", 0).coerceIn(0, 2))
    val tailscaleMode = _tailscaleMode.asStateFlow()
    private var linkTransport = ""

    fun setTailscaleMode(mode: Int) {
        require(mode in 0..2)
        if (OpenUUNativeBridge.nativeSetTailscaleMode(mode) != 0) return
        _tailscaleMode.value = mode
        hostPrefs.edit().putInt("tailscale_mode", mode).apply()
    }

    // No host, accessibility, wireless debugging, or sideload updater initialization in Play builds.
    private inner class StandaloneFeatures {
        val localHostState: StateFlow<LocalHostUiState> = AndroidHostService.hostState
        val enhancedEngineState: StateFlow<EnhancedEngineState> = WirelessAdbActivator.state

        val _preferredHostMode = MutableStateFlow(
            WirelessAdbActivator.loadPreferredMode(appContext)
        )
        val preferredHostMode: StateFlow<AndroidHostMode> = _preferredHostMode.asStateFlow()

        val _virtualWindowScale = MutableStateFlow(
            WirelessAdbActivator.loadVirtualWindowScale(appContext)
        )
        val virtualWindowScale: StateFlow<VirtualWindowScalePreset> = _virtualWindowScale.asStateFlow()

        val _hostQualityPreset = MutableStateFlow(
            StreamQualityPreset.fromPref(hostPrefs.getString("host_quality_preset", "auto"))
        )
        val hostQualityPreset: StateFlow<StreamQualityPreset> = _hostQualityPreset.asStateFlow()

        val _allowLanScreenOff = MutableStateFlow(
            hostPrefs.getBoolean("allow_lan_screen_off", false)
        )
        val allowLanScreenOff: StateFlow<Boolean> = _allowLanScreenOff.asStateFlow()

        val _isAccessibilityEnabled = MutableStateFlow(
            OpenUURemoteInputService.isEnabledInSettings(appContext)
        )
        val isAccessibilityEnabled: StateFlow<Boolean> = _isAccessibilityEnabled.asStateFlow()

        val _suppressHostAntiFraud = MutableStateFlow(
            hostPrefs.getBoolean("suppress_host_antifraud", false)
        )
        val suppressHostAntiFraud: StateFlow<Boolean> = _suppressHostAntiFraud.asStateFlow()

        val _savedHostPin = MutableStateFlow(
            hostPrefs.getString("host_pin", "")?.trim().orEmpty()
        )
        val savedHostPin: StateFlow<String> = _savedHostPin.asStateFlow()

        val updater = AppUpdater(
            appContext = appContext,
            scope = viewModelScope,
            coordUrlProvider = { _identity.value.wanConfig.coordUrl.ifBlank { "https://openuu.1kb.ren" } },
            onLog = { msg -> appendLog(msg) }
        )
    }

    private val standaloneFeatures = if (BuildConfig.OPENUU_PLAY) null else StandaloneFeatures()
    private val standalone get() = checkNotNull(standaloneFeatures)
    val localHostState: StateFlow<LocalHostUiState> get() = standalone.localHostState
    val enhancedEngineState: StateFlow<EnhancedEngineState> get() = standalone.enhancedEngineState
    val preferredHostMode: StateFlow<AndroidHostMode> get() = standalone.preferredHostMode
    val virtualWindowScale: StateFlow<VirtualWindowScalePreset> get() = standalone.virtualWindowScale
    val hostQualityPreset: StateFlow<StreamQualityPreset> get() = standalone.hostQualityPreset
    val allowLanScreenOff: StateFlow<Boolean> get() = standalone.allowLanScreenOff
    val isAccessibilityEnabled: StateFlow<Boolean> get() = standalone.isAccessibilityEnabled
    val suppressHostAntiFraud: StateFlow<Boolean> get() = standalone.suppressHostAntiFraud
    val savedHostPin: StateFlow<String> get() = standalone.savedHostPin
    val updater: AppUpdater get() = standalone.updater

    val videoDecoder: VideoDecoderSurface = VideoDecoderSurface(
        onTelemetry = { telemetry ->
            if (telemetry.generation == videoDecoder.currentGeneration) {
                _videoTelemetry.value = telemetry
                checkAndRunE2EAutoTest(telemetry.decodedFrames)
            }
        },
        onRequestKeyframe = {
            val winId = activeWindowIdAtomic
            if (runtimeHandle != 0L && winId != 0) {
                OpenUUNativeBridge.nativeRequestKeyframe(runtimeHandle, winId)
            }
        }
    )

    private val clipboardListener = if (BuildConfig.OPENUU_PLAY) null else ClipboardManager.OnPrimaryClipChangedListener {
        if (!_connectionPhase.value.isConnected) return@OnPrimaryClipChangedListener
        pushLocalClipboardToHost(silent = true)
    }

    init {
        L10n.init(appContext)
        acquireMulticastLock()
        initNativeRuntime()
        runCatching {
            clipboardListener?.let { clipboardManager?.addPrimaryClipChangedListener(it) }
        }.onFailure {
            Log.w(TAG, "Clipboard listener registration restricted by OEM", it)
        }
        startNsdDiscovery()
        startDiscoveryPollingLoop()
        if (!BuildConfig.OPENUU_PLAY) observeHostLogsAndAccessibility()
        observeLanguageChanges()
        if (!BuildConfig.OPENUU_PLAY) {
            WirelessAdbActivator.refreshStatusAsync(appContext, trySilentReconnect = true)
        }
    }

    fun setAppLanguage(lang: AppLanguage) {
        L10n.setSelection(appContext, lang)
    }

    private fun observeLanguageChanges() {
        viewModelScope.launch {
            L10n.resolvedFlow.collect {
                if (!BuildConfig.OPENUU_PLAY) {
                    updater.refreshLocalizedStatus()
                    AndroidHostService.refreshLocalizedState()
                    WirelessAdbActivator.refreshLocalizedStatus()
                }
                refreshLocalizedLinkBadge()
                if (_connectionPhase.value is ConnectionPhase.Idle) {
                    _statusMessage.value = L10n.t("vm.disconnected")
                }
            }
        }
    }

    private fun refreshLocalizedLinkBadge() {
        val mode = _linkMode.value
        val rtt = _linkRttMs.value
        if (mode.isBlank()) return
        val label = if (linkTransport == "tailscale_system") "Tailscale" else when (mode) {
            "lan" -> L10n.t("vm.link_lan")
            "wan_direct" -> L10n.t("vm.link_p2p")
            "wan_relay" -> L10n.t("vm.link_relay")
            else -> mode
        }
        _linkBadge.value = if (rtt > 0) "$label · ${rtt}ms" else label
    }

    private fun observeHostLogsAndAccessibility() {
        var seenHostLogCount = 0
        viewModelScope.launch {
            AndroidHostService.hostLogs.collect { list ->
                if (list.size > seenHostLogCount) {
                    val delta = list.subList(seenHostLogCount, list.size)
                    delta.forEach { appendLog(it) }
                }
                seenHostLogCount = list.size
            }
        }
        viewModelScope.launch {
            OpenUURemoteInputService.connectedFlow.collect { connected ->
                standalone._isAccessibilityEnabled.value =
                    connected || OpenUURemoteInputService.isEnabledInSettings(appContext)
            }
        }
        viewModelScope.launch {
            AndroidHostService.hostState.collect { st ->
                if (st.pin.isNotBlank() && st.pin != standalone._savedHostPin.value) {
                    standalone._savedHostPin.value = st.pin
                }
                if (st.isRunning) {
                    refreshIdentityAndDeviceBook()
                }
            }
        }
    }

    fun refreshAccessibilityStatus() {
        standalone._isAccessibilityEnabled.value =
            OpenUURemoteInputService.instance != null ||
                OpenUURemoteInputService.isEnabledInSettings(appContext)
        standalone._preferredHostMode.value = WirelessAdbActivator.loadPreferredMode(appContext)
        standalone._virtualWindowScale.value = WirelessAdbActivator.loadVirtualWindowScale(appContext)
        WirelessAdbActivator.refreshStatusAsync(appContext, trySilentReconnect = true)
    }

    fun setPreferredHostMode(mode: AndroidHostMode) {
        WirelessAdbActivator.savePreferredMode(appContext, mode)
        standalone._preferredHostMode.value = mode
        if (mode == AndroidHostMode.ENHANCED_MULTI_WINDOW) {
            WirelessAdbActivator.refreshStatusAsync(appContext, trySilentReconnect = true)
        }
    }

    fun setVirtualWindowScale(preset: VirtualWindowScalePreset) {
        WirelessAdbActivator.saveVirtualWindowScale(appContext, preset)
        standalone._virtualWindowScale.value = preset
        if (localHostState.value.isRunning &&
            localHostState.value.hostMode == AndroidHostMode.ENHANCED_MULTI_WINDOW
        ) {
            runCatching {
                appContext.startService(
                    android.content.Intent(appContext, AndroidHostService::class.java).apply {
                        action = AndroidHostService.ACTION_UPDATE_VIRTUAL_DPI
                        putExtra(AndroidHostService.EXTRA_VIRTUAL_BASE_DPI, preset.baseDpi)
                    }
                )
            }
        }
    }

    fun setHostQualityPreset(preset: StreamQualityPreset) {
        hostPrefs.edit().putString("host_quality_preset", preset.prefValue).apply()
        standalone._hostQualityPreset.value = preset
        if (localHostState.value.isRunning) {
            runCatching {
                appContext.startService(
                    android.content.Intent(appContext, AndroidHostService::class.java).apply {
                        action = AndroidHostService.ACTION_UPDATE_HOST_QUALITY
                        putExtra(AndroidHostService.EXTRA_HOST_QUALITY, preset.prefValue)
                    }
                )
            }
        }
    }

    fun setAllowLanScreenOff(allowed: Boolean) {
        hostPrefs.edit().putBoolean("allow_lan_screen_off", allowed).apply()
        standalone._allowLanScreenOff.value = allowed
        if (localHostState.value.isRunning) {
            runCatching {
                appContext.startService(
                    android.content.Intent(appContext, AndroidHostService::class.java).apply {
                        action = AndroidHostService.ACTION_UPDATE_ALLOW_LAN_SCREEN_OFF
                        putExtra(AndroidHostService.EXTRA_ALLOW_LAN_SCREEN_OFF, allowed)
                    }
                )
            }
        }
    }

    fun setLocalHostScreenOffNow(screenOff: Boolean) {
        if (!localHostState.value.isRunning) return
        runCatching {
            appContext.startService(
                android.content.Intent(appContext, AndroidHostService::class.java).apply {
                    action = AndroidHostService.ACTION_SET_HOST_SCREEN_OFF
                    putExtra(AndroidHostService.EXTRA_SCREEN_OFF_TARGET, screenOff)
                }
            )
        }
    }

    fun ensureInitialHostPin(): String {
        val cur = standalone._savedHostPin.value
        if (cur.isNotBlank()) return cur
        val generated = OpenUUNativeBridge.nativeGenerateAccessCode(false).ifBlank { "123456" }
        hostPrefs.edit().putString("host_pin", generated).apply()
        standalone._savedHostPin.value = generated
        return generated
    }

    fun setSuppressHostAntiFraud(suppress: Boolean) {
        hostPrefs.edit().putBoolean("suppress_host_antifraud", suppress).apply()
        standalone._suppressHostAntiFraud.value = suppress
    }

    fun startLocalHostWithProjection(resultCode: Int, resultData: android.content.Intent) {
        val pin = ensureInitialHostPin()
        val svcIntent = android.content.Intent(appContext, AndroidHostService::class.java).apply {
            action = AndroidHostService.ACTION_START_HOST
            putExtra(AndroidHostService.EXTRA_HOST_MODE, AndroidHostMode.BASIC_FULLSCREEN.prefValue)
            putExtra(AndroidHostService.EXTRA_RESULT_CODE, resultCode)
            putExtra(AndroidHostService.EXTRA_RESULT_DATA, resultData)
            putExtra(AndroidHostService.EXTRA_PREFERRED_PIN, pin)
            putExtra(AndroidHostService.EXTRA_BIND_PORT, OpenUUConstants.DEFAULT_PORT)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            appContext.startForegroundService(svcIntent)
        } else {
            appContext.startService(svcIntent)
        }
    }

    fun startLocalHostEnhanced(
        port: Int = OpenUUConstants.DEFAULT_PORT,
        pin: String = ""
    ) {
        val cleanPin = pin.ifBlank { ensureInitialHostPin() }
        hostPrefs.edit().putString("host_pin", cleanPin).apply()
        standalone._savedHostPin.value = cleanPin
        WirelessAdbActivator.savePreferredMode(appContext, AndroidHostMode.ENHANCED_MULTI_WINDOW)
        standalone._preferredHostMode.value = AndroidHostMode.ENHANCED_MULTI_WINDOW
        val svcIntent = android.content.Intent(appContext, AndroidHostService::class.java).apply {
            action = AndroidHostService.ACTION_START_HOST
            putExtra(AndroidHostService.EXTRA_HOST_MODE, AndroidHostMode.ENHANCED_MULTI_WINDOW.prefValue)
            putExtra(AndroidHostService.EXTRA_BIND_PORT, port)
            putExtra(AndroidHostService.EXTRA_PREFERRED_PIN, cleanPin)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            appContext.startForegroundService(svcIntent)
        } else {
            appContext.startService(svcIntent)
        }
    }

    fun startLocalHostEnhancedE2E(adbConnectPort: Int, hostPort: Int, pin: String) {
        viewModelScope.launch(Dispatchers.IO) {
            val activated = if (adbConnectPort > 0) {
                WirelessAdbActivator.spawnPrivViaAdbConnectPort(
                    context = appContext,
                    connectPort = adbConnectPort,
                    silent = false
                )
            } else {
                val (p, t) = WirelessAdbActivator.ensurePrivCredentials(appContext)
                PrivDaemonClient.probeRunning(p, t).alive
            }
            if (!activated) {
                Log.e(E2E_TAG, "ENHANCED_PRIV_ACTIVATE_FAILED adbPort=$adbConnectPort")
                return@launch
            }
            Log.i(E2E_TAG, "ENHANCED_PRIV_ACTIVE starting hostPort=$hostPort")
            startLocalHostEnhanced(port = hostPort, pin = pin)
        }
    }

    fun startLocalHostSyntheticE2E(port: Int, pin: String) {
        val cleanPin = pin.ifBlank { ensureInitialHostPin() }
        hostPrefs.edit().putString("host_pin", cleanPin).apply()
        standalone._savedHostPin.value = cleanPin
        WirelessAdbActivator.savePreferredMode(appContext, AndroidHostMode.BASIC_FULLSCREEN)
        standalone._preferredHostMode.value = AndroidHostMode.BASIC_FULLSCREEN
        val svcIntent = android.content.Intent(appContext, AndroidHostService::class.java).apply {
            action = AndroidHostService.ACTION_START_HOST
            putExtra(AndroidHostService.EXTRA_HOST_MODE, AndroidHostMode.BASIC_FULLSCREEN.prefValue)
            putExtra(AndroidHostService.EXTRA_SYNTHETIC_MODE, true)
            putExtra(AndroidHostService.EXTRA_BIND_PORT, port)
            putExtra(AndroidHostService.EXTRA_PREFERRED_PIN, cleanPin)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            appContext.startForegroundService(svcIntent)
        } else {
            appContext.startService(svcIntent)
        }
    }

    fun stopLocalHost() {
        val svcIntent = android.content.Intent(appContext, AndroidHostService::class.java).apply {
            action = AndroidHostService.ACTION_STOP_HOST
        }
        appContext.startService(svcIntent)
    }

    fun disconnectIncomingHostClient() {
        val svcIntent = android.content.Intent(appContext, AndroidHostService::class.java).apply {
            action = AndroidHostService.ACTION_DISCONNECT_CLIENT
        }
        appContext.startService(svcIntent)
    }

    fun regenerateLocalHostPin() {
        if (localHostState.value.isRunning) {
            val svcIntent = android.content.Intent(appContext, AndroidHostService::class.java).apply {
                action = AndroidHostService.ACTION_REFRESH_PIN
            }
            appContext.startService(svcIntent)
        } else {
            val fresh = OpenUUNativeBridge.nativeGenerateAccessCode(false).ifBlank { "123456" }
            hostPrefs.edit().putString("host_pin", fresh).apply()
            standalone._savedHostPin.value = fresh
            appendLog(L10n.t("vm.log_pin_gen"))
        }
    }

    private fun acquireMulticastLock() {
        try {
            val wifi = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            multicastLock = wifi?.createMulticastLock("openuu-mdns-lock")?.apply {
                setReferenceCounted(false)
                acquire()
            }
            appendLog(L10n.t("vm.log_mcast_ok"))
        } catch (e: Throwable) {
            appendLog(L10n.t("vm.log_mcast_fail", e.message ?: ""))
        }
    }

    private fun initNativeRuntime() {
        try {
            val tlsRc = OpenUUNativeBridge.nativeInitAndroidContext(appContext)
            OpenUUNativeBridge.nativeSetTailscaleMode(_tailscaleMode.value)
            if (tlsRc != 0) {
                Log.w(TAG, "nativeInitAndroidContext returned $tlsRc")
                appendLog(L10n.t("vm.log_tls_err", tlsRc))
            } else {
                appendLog(L10n.t("vm.log_tls_ok"))
            }

            val cfgDir = appContext.filesDir.absolutePath
            val cacheDir = appContext.cacheDir.absolutePath
            OpenUUNativeBridge.nativeSetAppDirs(cfgDir, cacheDir)

            val deviceName = "${Build.MANUFACTURER} ${Build.MODEL}".trim().ifBlank { "OpenUU-Android" }
            val handle = OpenUUNativeBridge.nativeCreateRuntime(deviceName, this)
            if (handle == 0L) {
                appendLog(L10n.t("vm.log_rt_fail"))
                return
            }
            // Keep the identity, trusted peers and device book during a same-package
            // upgrade. Migrate just insecure WAN settings before any networking.
            if (BuildConfig.OPENUU_PLAY) {
                try {
                    val raw = JSONObject(OpenUUNativeBridge.nativeGetIdentityJson(handle)).getJSONObject("wan_config")
                    val saved = WanConfig.fromJson(raw)
                    val secure = saved.forPlay()
                    if (saved != secure || raw.optBoolean("allow_direct_interface", false)) {
                        check(OpenUUNativeBridge.nativeSetWanConfigJson(handle, secure.toJson()) == 0)
                    }
                } catch (error: Exception) {
                    OpenUUNativeBridge.nativeDestroyRuntime(handle)
                    throw error
                }
            }
            runtimeHandle = handle
            OpenUUNativeBridge.nativeStartDiscovery(runtimeHandle)
            registerNetworkChangeMonitor()
            if (!BuildConfig.OPENUU_PLAY) ensureInitialHostPin()
            refreshIdentityAndDeviceBook()
            appendLog(L10n.t("vm.log_core_ready", deviceName))
        } catch (e: Throwable) {
            Log.e(TAG, "Failed to init native runtime", e)
            appendLog(L10n.t("vm.log_core_err", e.message ?: ""))
        }
    }

    private fun registerNetworkChangeMonitor() {
        runCatching {
            val cm = appContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return
            connectivityManager = cm
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    val netHandle = network.networkHandle
                    val prev = lastObservedNetworkHandle
                    lastObservedNetworkHandle = netHandle
                    if (prev != -1L && prev != netHandle) {
                        val rt = runtimeHandle
                        if (rt != 0L) {
                            Log.i(TAG, "Default network changed ($prev -> $netHandle), notifying native runtime")
                            OpenUUNativeBridge.nativeNotifyNetworkChange(rt)
                        }
                    }
                }

                override fun onLost(network: Network) {
                    if (lastObservedNetworkHandle == network.networkHandle) {
                        lastObservedNetworkHandle = 0L
                        val rt = runtimeHandle
                        if (rt != 0L) {
                            Log.i(TAG, "Default network lost (${network.networkHandle}), notifying native runtime")
                            OpenUUNativeBridge.nativeNotifyNetworkChange(rt)
                        }
                    }
                }
            }
            networkCallback = callback
            cm.registerDefaultNetworkCallback(callback)
        }.onFailure {
            Log.w(TAG, "Failed to register default network callback", it)
        }
    }

    private fun publishMergedPeers() {
        val merged = LinkedHashMap<String, DiscoveredPeer>()
        for (peer in rustPeersRef.get()) {
            val key = peer.deviceId.ifBlank { "${peer.primaryAddress}:${peer.port}" }
            merged[key] = peer
        }
        for (peer in nsdPeersMap.values) {
            val key = peer.deviceId.ifBlank { "${peer.primaryAddress}:${peer.port}" }
            val existing = merged[key]
            if (existing == null) {
                merged[key] = peer
            } else {
                val combinedAddrs = (existing.addresses + peer.addresses).distinct()
                merged[key] = existing.copy(
                    addresses = combinedAddrs,
                    deviceCode = existing.deviceCode.ifBlank { peer.deviceCode },
                    endpointId = existing.endpointId.ifBlank { peer.endpointId }
                )
            }
        }
        _discoveredPeers.value = merged.values.toList()
    }

    private fun startNsdDiscovery() {
        viewModelScope.launch(Dispatchers.IO) {
            for (service in nsdResolveQueue) {
                resolveNsdServiceSequential(service)
            }
        }
        runCatching {
            val mgr = appContext.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
            nsdManager = mgr
            val listener = object : NsdManager.DiscoveryListener {
                override fun onDiscoveryStarted(regType: String) {
                    Log.i(TAG, "NSD discovery started: $regType")
                }

                override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                    if (serviceInfo.serviceType.contains("_openuu._udp")) {
                        nsdResolveQueue.trySend(serviceInfo)
                    }
                }

                override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                    if (nsdPeersMap.remove(serviceInfo.serviceName) != null) {
                        publishMergedPeers()
                    }
                }

                override fun onDiscoveryStopped(serviceType: String) {
                    Log.i(TAG, "NSD discovery stopped: $serviceType")
                }

                override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "NSD startDiscoveryFailed: $errorCode")
                    runCatching { mgr.stopServiceDiscovery(this) }
                }

                override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                    Log.w(TAG, "NSD stopDiscoveryFailed: $errorCode")
                }
            }
            nsdDiscoveryListener = listener
            mgr.discoverServices("_openuu._udp.", NsdManager.PROTOCOL_DNS_SD, listener)
        }.onFailure {
            Log.w(TAG, "NSD discovery init failed", it)
        }
    }

    @Suppress("DEPRECATION")
    private suspend fun resolveNsdServiceSequential(serviceInfo: NsdServiceInfo) {
        val mgr = nsdManager ?: return
        val deferred = CompletableDeferred<NsdServiceInfo?>()
        runCatching {
            mgr.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                    deferred.complete(null)
                }

                override fun onServiceResolved(info: NsdServiceInfo) {
                    deferred.complete(info)
                }
            })
        }.onFailure {
            deferred.complete(null)
        }
        val resolved = withTimeoutOrNull(4000L) { deferred.await() } ?: return
        runCatching {
            val hostAddr = resolved.host?.hostAddress?.substringBefore('%')?.trim().orEmpty()
            val port = resolved.port
            if (hostAddr.isEmpty() || port <= 0) return
            val attrs = resolved.attributes
            fun txt(key: String): String =
                attrs[key]?.let { String(it, Charsets.UTF_8).trim() }.orEmpty()

            val deviceId = txt("id").ifBlank { resolved.serviceName }
            val selfId = _identity.value.deviceId
            if (selfId.isNotBlank() && deviceId == selfId) return

            val peer = DiscoveredPeer(
                deviceId = deviceId,
                deviceName = txt("name").ifBlank { resolved.serviceName },
                os = txt("os").ifBlank { "macos" },
                addresses = listOf(hostAddr),
                port = port,
                protocolVersion = txt("v").toIntOrNull() ?: 1,
                deviceCode = txt("code"),
                endpointId = txt("pk")
            )
            nsdPeersMap[resolved.serviceName] = peer
            publishMergedPeers()
        }
    }

    private fun startDiscoveryPollingLoop() {
        viewModelScope.launch(Dispatchers.IO) {
            while (true) {
                if (runtimeHandle != 0L) {
                    val json = OpenUUNativeBridge.nativeListPeersJson(runtimeHandle)
                    rustPeersRef.set(DiscoveredPeer.parseList(json))
                    publishMergedPeers()
                }
                delay(2500L)
            }
        }
    }

    fun selectTab(tab: MainTab) {
        _selectedTab.value = tab
    }

    fun refreshIdentityAndDeviceBook() {
        if (runtimeHandle == 0L) return
        val snap = IdentitySnapshot.parse(OpenUUNativeBridge.nativeGetIdentityJson(runtimeHandle))
        _identity.value = snap
        _deviceBook.value = deviceBookRepo.syncFromTrustedPeers(snap.trustedPeers)
    }

    fun connectSmart(target: String, defaultPort: Int = OpenUUConstants.DEFAULT_PORT, pin: String = "") {
        val cleanTarget = DeviceBookRepository.sanitizeTargetForUse(target)
        if (cleanTarget.isEmpty() || runtimeHandle == 0L) return
        clearConnectionTracking()
        val msg = L10n.t("vm.connecting_to", cleanTarget)
        _connectionPhase.value = ConnectionPhase.Connecting(msg)
        _statusMessage.value = msg
        _linkBadge.value = L10n.t("vm.handshaking")
        appendLog(L10n.t("vm.log_smart_connect", cleanTarget))
        val rc = OpenUUNativeBridge.nativeConnectSmart(runtimeHandle, cleanTarget, defaultPort, pin.trim())
        if (rc != 0) {
            _connectionPhase.value = ConnectionPhase.Error(L10n.t("vm.err_invalid_params", rc))
            appendLog(L10n.t("vm.log_smart_err", rc))
        }
    }

    fun connectDirect(hostIp: String, port: Int, pin: String) {
        if (_tailscaleMode.value != 0) return connectSmart(hostIp, port, pin)
        val cleanIp = hostIp.trim()
        if (cleanIp.isEmpty() || runtimeHandle == 0L) return
        clearConnectionTracking()
        val msg = L10n.t("vm.connecting_to", "$cleanIp:$port")
        _connectionPhase.value = ConnectionPhase.Connecting(msg)
        _statusMessage.value = msg
        _linkBadge.value = L10n.t("vm.direct_handshaking")
        appendLog(L10n.t("vm.log_lan_connect", cleanIp, port))
        val rc = OpenUUNativeBridge.nativeConnectClient(runtimeHandle, cleanIp, port, pin.trim())
        if (rc != 0) {
            _connectionPhase.value = ConnectionPhase.Error(L10n.t("vm.err_invalid_direct", rc))
        }
    }

    fun clearConnectionError() {
        if (_connectionPhase.value is ConnectionPhase.Error) {
            _connectionPhase.value = ConnectionPhase.Idle
        }
    }

    fun disconnect() {
        if (runtimeHandle != 0L) {
            OpenUUNativeBridge.nativeDisconnect(runtimeHandle)
        }
        resetSessionState()
        _connectionPhase.value = ConnectionPhase.Idle
        _statusMessage.value = L10n.t("vm.disconnected_done")
        appendLog(L10n.t("vm.log_user_disc"))
    }

    private fun clearConnectionTracking() {
        routeOptimization.reset()
        _linkMode.value = ""
        linkTransport = ""
        _linkRttMs.value = 0
        _linkBadge.value = ""
        knownNormalWindowIds.clear()
        hadPriorTopology = false
        userPausedAtLauncher = false
        pendingFullDesktopSelect = false
        windowHistory.clear()
        windowNoticeSeq++
        _windowSwitchNotice.value = null
        _popoverReadyIds.value = emptySet()
        synchronized(pendingFramesLock) {
            pendingWindowFrames.clear()
        }
        dragTargetWindowId = 0
        dragTargetRelX = 0f
        dragTargetRelY = 0f
    }

    private fun bufferPendingWindowFrame(
        windowId: Int,
        codec: Int,
        flags: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        data: ByteArray
    ) {
        val isKey = (flags and 0x01) != 0
        synchronized(pendingFramesLock) {
            if (!pendingWindowFrames.containsKey(windowId) && pendingWindowFrames.size >= 12) {
                val oldestKey = pendingWindowFrames.keys.firstOrNull()
                if (oldestKey != null) pendingWindowFrames.remove(oldestKey)
            }
            val list = pendingWindowFrames.getOrPut(windowId) { ArrayList(8) }
            if (isKey) {
                list.clear()
            } else if (list.size >= MAX_PENDING_QUEUE_FRAMES) {
                // A partial GOP would leave a gap before the next live
                // delta. Wait for a fresh IDR instead of replaying it.
                pendingWindowFrames.remove(windowId)
                return
            }
            list.add(
                BufferedVideoPacket(
                    codec = codec,
                    flags = flags,
                    timestampUs = timestampUs,
                    width = width,
                    height = height,
                    data = data.copyOf()
                )
            )
        }
    }

    private fun drainPendingFramesInto(windowId: Int, decoder: VideoDecoderSurface) {
        val drained: List<BufferedVideoPacket>? = synchronized(pendingFramesLock) {
            pendingWindowFrames.remove(windowId)
        }
        drained?.forEach { pkt ->
            decoder.submitFrame(pkt.codec, pkt.flags, pkt.timestampUs, pkt.width, pkt.height, pkt.data)
        }
    }

    // Publish the new destination and transfer early packets atomically with
    // respect to the native video callback. A fast IDR must not race reset.
    private fun resetMainStream(windowId: Int) {
        synchronized(pendingFramesLock) {
            videoDecoder.resetStream()
            activeWindowIdAtomic = windowId
            _selectedWindowId.value = windowId
            _videoTelemetry.value = VideoTelemetry()
            if (windowId != 0) drainPendingFramesInto(windowId, videoDecoder)
        }
    }

    private fun markPopoverFrameReady(windowId: Int) {
        viewModelScope.launch(Dispatchers.Main.immediate) {
            if (_activePopovers.value.any { it.windowId == windowId }) {
                _popoverReadyIds.value = _popoverReadyIds.value + windowId
            }
        }
    }

    private fun releaseAllPopoverDecoders() {
        val keys = popoverDecoders.keys.toList()
        for (id in keys) {
            popoverDecoders.remove(id)?.release()
        }
        _popoverReadyIds.value = emptySet()
    }

    fun getOrCreatePopoverDecoder(windowId: Int): VideoDecoderSurface {
        var newlyCreated = false
        val decoder = popoverDecoders.computeIfAbsent(windowId) { popWinId ->
            newlyCreated = true
            VideoDecoderSurface(
                isPopover = true,
                onTelemetry = { /* Popover surfaces do not overwrite main stream telemetry */ },
                onRequestKeyframe = {
                    val handle = runtimeHandle
                    if (handle != 0L && popWinId != 0) {
                        OpenUUNativeBridge.nativeRequestKeyframe(handle, popWinId)
                    }
                },
                onFirstFrameRendered = {
                    markPopoverFrameReady(popWinId)
                }
            )
        }
        if (newlyCreated) {
            drainPendingFramesInto(windowId, decoder)
        }
        return decoder
    }

    private fun recomputeWindowBuckets(allWindows: List<WindowTopologyItem>, selectedId: Int) {
        val normals = allWindows.filter { it.kind != 2 }
        _normalWindows.value = normals

        val popovers = allWindows.filter { pop ->
            pop.kind == 2 && (
                pop.parentWindowId == selectedId ||
                    pop.parentWindowId == 0 ||
                    normals.size <= 1
                )
        }
        _activePopovers.value = popovers

        // Pre-create decoders for active popovers and release decoders for closed popovers
        val activePopoverIds = popovers.map { it.windowId }.toSet()
        for (pop in popovers) {
            val dec = getOrCreatePopoverDecoder(pop.windowId)
            drainPendingFramesInto(pop.windowId, dec)
        }
        for (existingId in popoverDecoders.keys.toList()) {
            if (existingId !in activePopoverIds) {
                popoverDecoders.remove(existingId)?.release()
            }
        }
        val filteredReady = _popoverReadyIds.value.intersect(activePopoverIds)
        if (filteredReady != _popoverReadyIds.value) {
            _popoverReadyIds.value = filteredReady
        }
    }

    private fun resetSessionState() {
        audioPlayer.stop()
        resetMainStream(0)
        clearConnectionTracking()
        releaseAllPopoverDecoders()
        _remoteApps.value = emptyList()
        _remoteWindows.value = emptyList()
        _normalWindows.value = emptyList()
        _activePopovers.value = emptyList()
        _showAppLauncher.value = true
        _manualFullscreen.value = false
        _remotePeerOs.value = ""
        _cursorKind.value = "arrow"
        userOverrodeTouchModeInSession = false
        _hasLoadedInstalledApps.value = false
        _appLibraryTab.value = RemoteAppLibraryTab.RUNNING
        _currentFontZoomOffset.value = 0
        lastSentViewportKey = ""
        lastSentStreamQuality = null
        lastQualityLink = ""
    }

    fun refreshRemoteApps(includeInstalled: Boolean? = null) {
        val handle = runtimeHandle
        if (handle == 0L) return
        val wantInstalled = includeInstalled ?: (_appLibraryTab.value == RemoteAppLibraryTab.ALL || _hasLoadedInstalledApps.value)
        if (wantInstalled) {
            _hasLoadedInstalledApps.value = true
        }
        OpenUUNativeBridge.nativeRequestAppListEx(handle, wantInstalled)
    }

    fun requestAllInstalledAppsIfNeeded() {
        val handle = runtimeHandle
        if (handle == 0L) return
        if (!_hasLoadedInstalledApps.value) {
            _hasLoadedInstalledApps.value = true
            OpenUUNativeBridge.nativeRequestAppListEx(handle, true)
        }
    }

    fun setAppLibraryTab(tab: RemoteAppLibraryTab) {
        _appLibraryTab.value = tab
        if (tab == RemoteAppLibraryTab.ALL && _connectionPhase.value.isConnected) {
            requestAllInstalledAppsIfNeeded()
        }
    }

    fun isAppPinned(bundleId: String): Boolean = _pinnedAppBundleIds.value.contains(bundleId)

    fun togglePinApp(bundleId: String) {
        if (bundleId.isBlank()) return
        val next = _pinnedAppBundleIds.value.toMutableList()
        if (!next.remove(bundleId)) {
            next.add(0, bundleId)
        }
        _pinnedAppBundleIds.value = next
        audioPrefs.edit().putString("pinned_remote_apps", next.joinToString("|")).apply()
    }

    fun isRemoteAndroidHost(): Boolean = _remotePeerOs.value == "android"

    fun openRemoteApp(bundleId: String, appName: String = bundleId, windowId: Int = 0) {
        if (runtimeHandle == 0L) return
        appendLog(L10n.t("vm.log_open_app", appName, bundleId))
        userPausedAtLauncher = false
        _showAppLauncher.value = false
        _remoteApps.value.firstOrNull { it.bundleId == bundleId }?.let { app ->
            _currentFontZoomOffset.value = app.zoomSteps
        }
        val isFullDesktopReq = bundleId == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID
        if (isFullDesktopReq) {
            pendingFullDesktopSelect = true
        } else {
            pendingFullDesktopSelect = false
        }
        synchronized(pendingFramesLock) {
            if (activeWindowIdAtomic == 0) resetMainStream(0)
        }
        syncStreamQualityToHost(force = true)
        if (isFullDesktopReq) {
            if (_normalWindows.value.any { it.windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID }) {
                selectRemoteWindow(OpenUUConstants.FULL_DESKTOP_WINDOW_ID)
            } else {
                val disabledKey = "disabled:w=${OpenUUConstants.FULL_DESKTOP_WINDOW_ID}"
                OpenUUNativeBridge.nativeSendMobileViewport(
                    runtimeHandle,
                    false,
                    0f,
                    0f,
                    lastCanvasDensityScale,
                    0,
                    if (lastCanvasIsTablet) "tablet" else "phone",
                    OpenUUConstants.FULL_DESKTOP_WINDOW_ID,
                    0,
                    false,
                    0
                )
                lastSentViewportKey = disabledKey
            }
        } else {
            syncMobileViewportToHost(force = true, targetWindowOverride = windowId)
        }
        OpenUUNativeBridge.nativeStartRemoteSession(runtimeHandle, bundleId, windowId)
    }

    fun performRemoteAppAction(action: Int, bundleId: String, pid: Long = 0L, windowId: Int = 0) {
        val handle = runtimeHandle
        if (handle == 0L || !_connectionPhase.value.isConnected) return
        OpenUUNativeBridge.nativeSendAppAction(handle, action, bundleId, pid.toInt(), windowId)
        if (action == RemoteAppActionCode.CLOSE_WINDOW && windowId != 0 && _remoteWindows.value.any { it.windowId == windowId }) {
            stopRemoteWindow(windowId)
        }
        viewModelScope.launch {
            delay(320L)
            if (_connectionPhase.value.isConnected) {
                refreshRemoteApps()
            }
        }
    }

    fun openFullDesktop() {
        openRemoteApp(OpenUUConstants.FULL_DESKTOP_BUNDLE_ID, L10n.t("device.full_desktop"))
    }

    fun selectRemoteWindow(windowId: Int) {
        userPausedAtLauncher = false
        if (windowId != 0) {
            pendingFullDesktopSelect = false
        }
        val prev = activeWindowIdAtomic
        if (windowId == prev && !_showAppLauncher.value) {
            recomputeWindowBuckets(_remoteWindows.value, windowId)
            return
        }
        if (prev != 0 && prev != windowId && _normalWindows.value.any { it.windowId == prev }) {
            windowHistory.remove(prev)
            windowHistory.addLast(prev)
        }
        dragTargetWindowId = 0
        resetMainStream(windowId)
        _showAppLauncher.value = false
        recomputeWindowBuckets(_remoteWindows.value, windowId)
        syncFontZoomStateForWindow(windowId)
        syncMobileViewportToHost(force = true, targetWindowOverride = windowId)
        if (windowId != 0) videoDecoder.requestIfWaiting()
    }

    fun enterRemoteWorkspace() {
        _selectedTab.value = MainTab.REMOTE
        if (_selectedWindowId.value == 0 && _normalWindows.value.isNotEmpty()) {
            userPausedAtLauncher = false
            val normals = _normalWindows.value
            val chosen = windowHistory.lastOrNull { id -> normals.any { it.windowId == id } }
                ?.let { id -> normals.firstOrNull { it.windowId == id } }
                ?: normals.firstOrNull { it.kind == 0 }
                ?: normals.first()
            selectRemoteWindow(chosen.windowId)
        }
    }

    fun canNavigateBackWindow(): Boolean {
        val cur = _selectedWindowId.value
        val normals = _normalWindows.value
        return windowHistory.any { id -> id != 0 && id != cur && normals.any { it.windowId == id } }
    }

    fun navigateBackWindow(): Boolean {
        val cur = _selectedWindowId.value
        val normals = _normalWindows.value
        while (windowHistory.isNotEmpty()) {
            val prevId = windowHistory.removeLast()
            val match = normals.firstOrNull { it.windowId == prevId && it.windowId != cur }
            if (match != null) {
                userPausedAtLauncher = false
                dragTargetWindowId = 0
                resetMainStream(match.windowId)
                _showAppLauncher.value = false
                recomputeWindowBuckets(_remoteWindows.value, match.windowId)
                syncFontZoomStateForWindow(match.windowId)
                syncMobileViewportToHost(force = true, targetWindowOverride = match.windowId)
                videoDecoder.requestIfWaiting()
                val seq = ++windowNoticeSeq
                _windowSwitchNotice.value = L10n.t("vm.notice_back_win", match.displayTitle)
                viewModelScope.launch {
                    delay(1800L)
                    if (windowNoticeSeq == seq) {
                        _windowSwitchNotice.value = null
                    }
                }
                return true
            }
        }
        return false
    }

    fun enterAppLauncherPage() {
        val prev = activeWindowIdAtomic
        if (prev != 0 && _normalWindows.value.any { it.windowId == prev }) {
            windowHistory.remove(prev)
            windowHistory.addLast(prev)
        }
        userPausedAtLauncher = true
        pendingFullDesktopSelect = false
        dragTargetWindowId = 0
        resetMainStream(0)
        _showAppLauncher.value = true
        _manualFullscreen.value = false
        recomputeWindowBuckets(_remoteWindows.value, 0)
        refreshRemoteApps()
    }

    fun dismissActivePopoversViaEsc(): Boolean {
        val topPop = _activePopovers.value.lastOrNull() ?: return false
        if (runtimeHandle == 0L) return false
        val targetId = if (activeWindowIdAtomic != 0) activeWindowIdAtomic else topPop.windowId
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, targetId, MacKeyCodes.ESCAPE, true, false, 0)
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, targetId, MacKeyCodes.ESCAPE, false, false, 0)
        return true
    }

    fun closeRemoteWindowTab(windowId: Int) {
        if (runtimeHandle == 0L || windowId == 0) return
        OpenUUNativeBridge.nativeSendKeyEvent(
            runtimeHandle,
            windowId,
            MacKeyCodes.W,
            true,
            false,
            MacModifiers.COMMAND or 256
        )
        OpenUUNativeBridge.nativeSendKeyEvent(
            runtimeHandle,
            windowId,
            MacKeyCodes.W,
            false,
            false,
            MacModifiers.COMMAND or 256
        )
        stopRemoteWindow(windowId)
    }

    fun stopRemoteWindow(windowId: Int) {
        if (runtimeHandle == 0L) return
        OpenUUNativeBridge.nativeStopRemoteSession(runtimeHandle, windowId)
        knownNormalWindowIds.remove(windowId)
        windowHistory.remove(windowId)
        val remaining = _remoteWindows.value.filterNot {
            it.windowId == windowId || (it.kind == 2 && it.parentWindowId == windowId)
        }
        _remoteWindows.value = remaining
        val remainingNormals = remaining.filter { it.kind != 2 }
        if (activeWindowIdAtomic == windowId) {
            dragTargetWindowId = 0
            var next = 0
            while (windowHistory.isNotEmpty()) {
                val candidate = windowHistory.removeLast()
                if (remainingNormals.any { it.windowId == candidate }) {
                    next = candidate
                    break
                }
            }
            if (next == 0) {
                next = (remainingNormals.firstOrNull { it.kind == 0 } ?: remainingNormals.firstOrNull())?.windowId ?: 0
            }
            resetMainStream(next)
            if (next == 0) {
                _showAppLauncher.value = true
            } else {
                _showAppLauncher.value = false
                videoDecoder.requestIfWaiting()
            }
        }
        recomputeWindowBuckets(remaining, _selectedWindowId.value)
    }

    fun togglePinLandscapeTabBar() {
        _pinLandscapeTabBar.value = !_pinLandscapeTabBar.value
    }

    fun setShowAppLauncher(show: Boolean) {
        _showAppLauncher.value = show
    }

    fun toggleDebugHud() {
        _showDebugHud.value = !_showDebugHud.value
    }

    fun toggleRemoteAudio() {
        val next = !_remoteAudioEnabled.value
        _remoteAudioEnabled.value = next
        audioPrefs.edit().putBoolean("remote_audio_enabled", next).apply()
        audioPlayer.setMuted(!next)
        if (runtimeHandle != 0L && _connectionPhase.value.isConnected) {
            OpenUUNativeBridge.nativeSendAudioControl(runtimeHandle, next, _muteHostAudio.value)
        }
    }

    fun toggleMuteHostAudio() {
        val next = !_muteHostAudio.value
        _muteHostAudio.value = next
        audioPrefs.edit().putBoolean("mute_host_audio", next).apply()
        if (runtimeHandle != 0L && _connectionPhase.value.isConnected) {
            OpenUUNativeBridge.nativeSendAudioControl(runtimeHandle, _remoteAudioEnabled.value, next)
        }
    }

    fun setTouchMode(mode: TouchMode, persistDefault: Boolean = false) {
        userOverrodeTouchModeInSession = true
        if (persistDefault || !isRemoteAndroidHost()) {
            audioPrefs.edit().putString("default_touch_mode", mode.prefValue).apply()
        }
        _touchMode.value = mode
    }

    fun cycleUserTouchMode(): TouchMode {
        val next = when (_touchMode.value) {
            TouchMode.SNUG_TOUCH -> TouchMode.TRACKPAD
            TouchMode.TRACKPAD -> TouchMode.DIRECT_TOUCH
            TouchMode.DIRECT_TOUCH -> if (isRemoteAndroidHost()) TouchMode.TRACKPAD else TouchMode.SNUG_TOUCH
        }
        setTouchMode(next)
        return next
    }

    fun setWindowLayoutMode(mode: RemoteWindowLayoutMode) {
        val changed = (_windowLayoutMode.value != mode)
        _windowLayoutMode.value = mode
        audioPrefs.edit().putString("window_layout_mode", mode.prefValue).apply()
        if (mode == RemoteWindowLayoutMode.SNUG_ADAPTIVE && !userOverrodeTouchModeInSession && !isRemoteAndroidHost()) {
            _touchMode.value = TouchMode.SNUG_TOUCH
        }
        if (changed && _connectionPhase.value.isConnected) {
            syncMobileViewportToHost(force = true)
        }
    }

    fun activeWindowBundleId(targetWinId: Int = _selectedWindowId.value): String {
        if (targetWinId == 0) return ""
        if (targetWinId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) return OpenUUConstants.FULL_DESKTOP_BUNDLE_ID
        return _remoteApps.value.firstOrNull { app -> app.windows.any { it.windowId == targetWinId } }?.bundleId.orEmpty()
    }

    fun isAppExcludedFromAdaptive(bundleId: String): Boolean =
        bundleId.isNotEmpty() && _layoutExcludedBundleIds.value.contains(bundleId)

    fun toggleWindowLayoutMode(): Boolean {
        if (isRemoteAndroidHost() || _selectedWindowId.value == OpenUUConstants.FULL_DESKTOP_WINDOW_ID) {
            return false
        }
        val bid = activeWindowBundleId()
        if (_windowLayoutMode.value == RemoteWindowLayoutMode.SNUG_ADAPTIVE && isAppExcludedFromAdaptive(bid)) {
            removeExcludedApp(bid)
            return true
        }
        val next = if (_windowLayoutMode.value == RemoteWindowLayoutMode.SNUG_ADAPTIVE) {
            RemoteWindowLayoutMode.PRESERVE
        } else {
            RemoteWindowLayoutMode.SNUG_ADAPTIVE
        }
        setWindowLayoutMode(next)
        return next == RemoteWindowLayoutMode.SNUG_ADAPTIVE
    }

    fun toggleExcludeCurrentAppFromAdaptive() {
        val bid = activeWindowBundleId()
        if (bid.isEmpty() || bid == OpenUUConstants.FULL_DESKTOP_BUNDLE_ID) return
        val cur = _layoutExcludedBundleIds.value.toMutableList()
        if (cur.contains(bid)) cur.remove(bid) else cur.add(bid)
        _layoutExcludedBundleIds.value = cur
        audioPrefs.edit().putString("layout_excluded_apps", cur.joinToString("|")).apply()
        if (_connectionPhase.value.isConnected) {
            syncMobileViewportToHost(force = true)
        }
    }

    fun removeExcludedApp(bundleId: String) {
        val cur = _layoutExcludedBundleIds.value.filter { it != bundleId }
        _layoutExcludedBundleIds.value = cur
        audioPrefs.edit().putString("layout_excluded_apps", cur.joinToString("|")).apply()
        if (_connectionPhase.value.isConnected) {
            syncMobileViewportToHost(force = true)
        }
    }

    fun setWindowDensityPercent(pct: Int) {
        val snapped = (((pct + 2) / 5) * 5).coerceIn(75, 150)
        if (_windowDensityPercent.value != snapped) {
            _windowDensityPercent.value = snapped
            audioPrefs.edit().putInt("window_density_pct", snapped).apply()
            if (_connectionPhase.value.isConnected) {
                syncMobileViewportToHost(force = true)
            }
        }
    }

    fun adjustWindowDensity(delta: Int) {
        setWindowDensityPercent(_windowDensityPercent.value + delta)
    }

    fun setHeightOverflowPolicy(policy: MobileHeightOverflowPolicy) {
        if (_heightOverflowPolicy.value != policy) {
            _heightOverflowPolicy.value = policy
            audioPrefs.edit().putInt("height_overflow_policy", policy.code).apply()
            if (_connectionPhase.value.isConnected) {
                syncMobileViewportToHost(force = true)
            }
        }
    }

    fun setDeferRestoreUntilDisconnect(defer: Boolean) {
        if (_deferRestoreUntilDisconnect.value != defer) {
            _deferRestoreUntilDisconnect.value = defer
            audioPrefs.edit().putBoolean("defer_restore_until_disconnect", defer).apply()
            if (_connectionPhase.value.isConnected) {
                syncMobileViewportToHost(force = true)
            }
        }
    }

    fun setFollowOrientationResize(follow: Boolean) {
        if (_followOrientationResize.value != follow) {
            _followOrientationResize.value = follow
            audioPrefs.edit().putBoolean("follow_orientation_resize", follow).apply()
            if (_connectionPhase.value.isConnected) {
                syncMobileViewportToHost(force = true)
            }
        }
    }

    fun setDisconnectGracePreset(preset: MobileDisconnectGracePreset) {
        if (_disconnectGracePreset.value != preset) {
            _disconnectGracePreset.value = preset
            audioPrefs.edit().putInt("disconnect_grace_secs", preset.seconds).apply()
            if (_connectionPhase.value.isConnected) {
                syncMobileViewportToHost(force = true)
            }
        }
    }

    fun estimatedRemoteLogicalWidthDp(): Int {
        val (cw, ch) = effectiveStableCanvasDp()
        val isLand = cw > ch
        val base = when {
            lastCanvasIsTablet -> maxOf(640.0, cw.toDouble() / 1.24)
            isLand -> maxOf(760.0, 430.0 / maxOf(0.36, (ch / maxOf(cw, 1f)).toDouble()))
            else -> 430.0
        }
        val pct = _windowDensityPercent.value.coerceIn(75, 150).toDouble()
        return maxOf(300, ((base * 100.0) / pct).toInt())
    }

    private fun postWindowSwitchNotice(text: String) {
        _windowSwitchNotice.value = text
        viewModelScope.launch {
            delay(1600L)
            if (_windowSwitchNotice.value == text) {
                _windowSwitchNotice.value = null
            }
        }
    }

    fun forceRestoreAllHostWindows() {
        val handle = runtimeHandle
        if (handle == 0L || !_connectionPhase.value.isConnected || isRemoteAndroidHost()) return
        val curWin = _selectedWindowId.value
        lastSentViewportKey = "disabled:w=$curWin"
        OpenUUNativeBridge.nativeSendMobileViewport(
            handle,
            false,
            0f,
            0f,
            lastCanvasDensityScale,
            0,
            if (lastCanvasIsTablet) "tablet" else "phone",
            curWin,
            0,
            false,
            0,
            _heightOverflowPolicy.value.code,
            _deferRestoreUntilDisconnect.value,
            true,
            _disconnectGracePreset.value.seconds,
            true
        )
        postWindowSwitchNotice(L10n.t("layout.restored_toast"))
    }

    fun triggerRightClickAtFocus() {
        if (_selectedWindowId.value == 0) return
        val cur = _cursorPos.value
        val nx = cur.x.coerceIn(0.02f, 0.98f)
        val ny = cur.y.coerceIn(0.02f, 0.98f)
        sendMouseNormalized(nx, ny, 1, 1, 1)
        sendMouseNormalized(nx, ny, 2, 1, 1)
    }

    fun cycleActiveWindow(step: Int) {
        val wins = _normalWindows.value
        if (wins.size < 2 || step == 0) return
        val curIdx = wins.indexOfFirst { it.windowId == _selectedWindowId.value }.let { if (it >= 0) it else 0 }
        val nextIdx = (curIdx + step + wins.size) % wins.size
        val target = wins[nextIdx]
        selectRemoteWindow(target.windowId)
        postWindowSwitchNotice(target.displayTitle)
    }

    fun setDensityPreset(preset: MobileDensityPreset) {
        _densityPreset.value = preset
        audioPrefs.edit().putString("mobile_density_preset", preset.prefValue).apply()
        val pct = when (preset) {
            MobileDensityPreset.AUTO -> 100
            MobileDensityPreset.SHARP -> 125
            MobileDensityPreset.WIDE -> 85
        }
        setWindowDensityPercent(pct)
    }

    fun reportCanvasViewport(
        widthDp: Float,
        heightDp: Float,
        densityScale: Float,
        isTablet: Boolean,
        isKeyboardOpen: Boolean
    ) {
        if (widthDp < 120f || heightDp < 120f) return
        lastCanvasDensityScale = densityScale.coerceIn(1f, 4f)
        lastCanvasIsTablet = isTablet
        val landscapeNow = widthDp > heightDp
        val orientationChanged = (activeCanvasIsLandscape != landscapeNow)
        activeCanvasIsLandscape = landscapeNow

        if (!isKeyboardOpen) {
            if (landscapeNow) {
                stableLandscapeCanvasW = widthDp
                stableLandscapeCanvasH = heightDp
            } else {
                stablePortraitCanvasW = widthDp
                stablePortraitCanvasH = heightDp
            }
            if (_connectionPhase.value.isConnected) {
                syncMobileViewportToHost(force = false)
            }
        } else if (orientationChanged && _connectionPhase.value.isConnected) {
            syncMobileViewportToHost(force = true)
        }
    }

    private fun effectiveStableCanvasDp(): Pair<Float, Float> {
        val useLandscape = if (_followOrientationResize.value) activeCanvasIsLandscape else false
        if (useLandscape && stableLandscapeCanvasW > 120f && stableLandscapeCanvasH > 120f) {
            return stableLandscapeCanvasW to stableLandscapeCanvasH
        }
        if (!useLandscape && stablePortraitCanvasW > 120f && stablePortraitCanvasH > 120f) {
            return stablePortraitCanvasW to stablePortraitCanvasH
        }
        val dm = appContext.resources.displayMetrics
        val density = dm.density.coerceAtLeast(1f)
        val sw = dm.widthPixels / density
        val sh = dm.heightPixels / density
        val w = if (useLandscape) maxOf(sw, sh) else minOf(sw, sh)
        val h = if (useLandscape) minOf(sw, sh) else (maxOf(sw, sh) - 86f)
        return maxOf(w, 320f) to maxOf(h, 240f)
    }

    private fun syncFontZoomStateForWindow(windowId: Int) {
        if (windowId == 0) return
        val owner = _remoteApps.value.firstOrNull { app -> app.windows.any { it.windowId == windowId } } ?: return
        _currentFontZoomOffset.value = owner.zoomSteps
    }

    fun adjustRemoteFontZoom(delta: Int) {
        if (!_connectionPhase.value.isConnected || delta == 0) return
        _currentFontZoomOffset.value = (_currentFontZoomOffset.value + delta).coerceIn(-6, 10)
        syncMobileViewportToHost(force = true, fontZoomDelta = delta)
    }

    fun resetRemoteFontZoom() {
        if (!_connectionPhase.value.isConnected) return
        val defSteps = if (lastCanvasIsTablet) 0 else 2
        _currentFontZoomOffset.value = defSteps
        syncMobileViewportToHost(
            force = true,
            fontZoomDelta = 0,
            hasDefaultZoomOverride = true,
            defaultZoomSteps = defSteps
        )
    }

    fun syncMobileViewportToHost(
        force: Boolean = false,
        targetWindowOverride: Int? = null,
        fontZoomDelta: Int = 0,
        hasDefaultZoomOverride: Boolean = false,
        defaultZoomSteps: Int = 2
    ) {
        val handle = runtimeHandle
        if (handle == 0L || !_connectionPhase.value.isConnected || isRemoteAndroidHost()) return

        val targetWin = targetWindowOverride ?: _selectedWindowId.value
        val isFullDesktop = (targetWin == OpenUUConstants.FULL_DESKTOP_WINDOW_ID)
        val targetBundle = activeWindowBundleId(targetWin)
        val isExcluded = isAppExcludedFromAdaptive(targetBundle)
        val shouldEnable = (_windowLayoutMode.value == RemoteWindowLayoutMode.SNUG_ADAPTIVE) && !isFullDesktop && !isExcluded
        val deviceKind = if (lastCanvasIsTablet) "tablet" else "phone"
        val dpr = lastCanvasDensityScale
        val heightPolicy = _heightOverflowPolicy.value.code
        val deferRestore = _deferRestoreUntilDisconnect.value
        val graceSecs = _disconnectGracePreset.value.seconds

        if (!shouldEnable) {
            val disabledKey = "disabled:w=$targetWin"
            if (force || lastSentViewportKey != disabledKey) {
                lastSentViewportKey = disabledKey
                OpenUUNativeBridge.nativeSendMobileViewport(
                    handle,
                    false,
                    0f,
                    0f,
                    dpr,
                    0,
                    deviceKind,
                    targetWin,
                    0,
                    false,
                    0,
                    heightPolicy,
                    deferRestore,
                    true,
                    graceSecs,
                    false
                )
            }
            return
        }

        val (cw, ch) = effectiveStableCanvasDp()
        val preferredWidth = estimatedRemoteLogicalWidthDp()

        val key = "en:${cw.toInt()}x${ch.toInt()}:p=$preferredWidth:w=$targetWin:hp=$heightPolicy:dr=$deferRestore:gr=$graceSecs"
        if (!force && fontZoomDelta == 0 && !hasDefaultZoomOverride && key == lastSentViewportKey) {
            return
        }
        lastSentViewportKey = key
        OpenUUNativeBridge.nativeSendMobileViewport(
            handle,
            true,
            cw,
            ch,
            dpr,
            preferredWidth,
            deviceKind,
            targetWin,
            fontZoomDelta,
            hasDefaultZoomOverride,
            defaultZoomSteps,
            heightPolicy,
            deferRestore,
            true,
            graceSecs,
            false
        )
    }

    fun setManualFullscreen(enabled: Boolean) {
        _manualFullscreen.value = enabled
    }

    fun toggleManualFullscreen() {
        _manualFullscreen.value = !_manualFullscreen.value
    }

    fun setVideoFitMode(mode: VideoFitMode) {
        _videoFitMode.value = mode
    }

    fun toggleVideoFitMode() {
        _videoFitMode.value = if (_videoFitMode.value == VideoFitMode.FIT) {
            VideoFitMode.FILL
        } else {
            VideoFitMode.FIT
        }
    }

    fun setStreamQualityPreset(preset: StreamQualityPreset) {
        _streamQualityPreset.value = preset
        audioPrefs.edit().putString("stream_quality_preset", preset.prefValue).apply()
        syncStreamQualityToHost(force = true)
    }

    fun syncStreamQualityToHost(force: Boolean = false) {
        val handle = runtimeHandle
        if (handle == 0L || !_connectionPhase.value.isConnected) return
        val link = _linkMode.value
        val resolved = _streamQualityPreset.value.resolveForLink(
            linkMode = link,
            rttMs = _linkRttMs.value,
            previous = lastSentStreamQuality.takeIf { link == lastQualityLink }
        )
        if (!force && resolved == lastSentStreamQuality) {
            lastQualityLink = link
            return
        }
        val result = OpenUUNativeBridge.nativeSendStreamQuality(
            handle,
            resolved.qualityMode,
            resolved.maxLongEdge,
            resolved.maxFps,
            resolved.maxBitrateKbps,
            resolved.preferHevc,
            false
        )
        if (result != 0) return
        lastSentStreamQuality = resolved
        lastQualityLink = link
        appendLog(
            L10n.t("vm.log_quality_synced", _streamQualityPreset.value.shortLabel) +
                "(${resolved.maxLongEdge}P · ${resolved.maxFps}fps · ${resolved.maxBitrateKbps}kbps)"
        )
    }

    fun updateCursorPos(normalized: Offset) {
        _cursorPos.value = Offset(
            normalized.x.coerceIn(0f, 1f),
            normalized.y.coerceIn(0f, 1f)
        )
    }

    fun toggleStickyModifier(bit: Int) {
        _stickyModifiers.value = _stickyModifiers.value xor bit
    }

    fun clearStickyModifiers() {
        _stickyModifiers.value = 0
    }

    fun dismissNotificationBanner() {
        _notificationBanner.value = null
    }

    fun attachVideoSurface(surface: Surface?) {
        videoDecoder.attachSurface(surface)
    }

    fun currentLogicalSize(): Pair<Float, Float> {
        val winId = activeWindowIdAtomic
        val tel = _videoTelemetry.value
        // Prefer frame-locked logical dimensions (`reportedWidth / 2`) from the currently decoded VideoFrame
        // header so asynchronous topology updates or in-place mobile window fitting never desync pointer coordinates.
        if (winId != 0 && tel.decodedFrames > 0L && tel.width > 0 && tel.height > 0) {
            return (tel.width / 2f) to (tel.height / 2f)
        }
        val topo = _remoteWindows.value.firstOrNull { it.windowId == winId }
        if (topo != null && topo.width > 0f && topo.height > 0f) {
            return topo.width to topo.height
        }
        val w = if (tel.width > 0) tel.width / 2f else 960f
        val h = if (tel.height > 0) tel.height / 2f else 600f
        return w to h
    }

    fun sendPopoverMouseDirect(
        popoverWindowId: Int,
        lx: Float,
        ly: Float,
        effectiveRelX: Float,
        effectiveRelY: Float,
        eventType: Int,
        button: Int,
        clickCount: Int
    ) {
        if (runtimeHandle == 0L || popoverWindowId == 0) return
        val mods = _stickyModifiers.value
        if (eventType == 1) {
            dragTargetWindowId = popoverWindowId
            dragTargetRelX = effectiveRelX
            dragTargetRelY = effectiveRelY
        } else if (eventType == 2 && dragTargetWindowId == popoverWindowId) {
            dragTargetWindowId = 0
            dragTargetRelX = 0f
            dragTargetRelY = 0f
        }
        OpenUUNativeBridge.nativeSendMouseEvent(
            runtimeHandle,
            popoverWindowId,
            lx,
            ly,
            eventType,
            button,
            clickCount,
            mods
        )
    }

    fun sendPopoverScrollDirect(
        popoverWindowId: Int,
        lx: Float,
        ly: Float,
        deltaX: Float,
        deltaY: Float,
        scrollPhase: Int = 0,
        momentumPhase: Int = 0,
        isContinuous: Boolean = true
    ) {
        if (runtimeHandle == 0L || popoverWindowId == 0) return
        OpenUUNativeBridge.nativeSendScrollEventPhased(
            runtimeHandle,
            popoverWindowId,
            lx,
            ly,
            deltaX,
            deltaY,
            isContinuous,
            _stickyModifiers.value,
            scrollPhase,
            momentumPhase
        )
    }

    fun sendMouseNormalized(
        nx: Float,
        ny: Float,
        eventType: Int,
        button: Int,
        clickCount: Int
    ) {
        if (runtimeHandle == 0L) return
        val (parentW, parentH) = currentLogicalSize()
        val rawPx = nx * parentW
        val rawPy = ny * parentH
        val px = nx.coerceIn(0f, 1f) * parentW
        val py = ny.coerceIn(0f, 1f) * parentH
        val mods = _stickyModifiers.value

        // Keep MOUSE_DRAG (3) and MOUSE_UP (2) routed to the same target window that received MOUSE_DOWN (1)
        if ((eventType == 3 || eventType == 2) && dragTargetWindowId != 0) {
            val targetId = dragTargetWindowId
            val (lx, ly) = when {
                targetId != activeWindowIdAtomic -> (rawPx - dragTargetRelX) to (rawPy - dragTargetRelY)
                else -> px to py
            }
            if (eventType == 2) {
                dragTargetWindowId = 0
                dragTargetRelX = 0f
                dragTargetRelY = 0f
            }
            OpenUUNativeBridge.nativeSendMouseEvent(
                runtimeHandle,
                targetId,
                lx,
                ly,
                eventType,
                button,
                clickCount,
                mods
            )
            return
        }

        // Hit-test topmost active popovers (kind == 2) first (using unclamped rawPx/rawPy so letterbox-overflow menus work!)
        val hitPopover = _activePopovers.value.asReversed().firstOrNull { pop ->
            pop.width > 1f && pop.height > 1f &&
                rawPx >= pop.relX && rawPx <= pop.relX + pop.width &&
                rawPy >= pop.relY && rawPy <= pop.relY + pop.height
        }
        if (hitPopover != null) {
            val lx = rawPx - hitPopover.relX
            val ly = rawPy - hitPopover.relY
            if (eventType == 1) {
                dragTargetWindowId = hitPopover.windowId
                dragTargetRelX = hitPopover.relX
                dragTargetRelY = hitPopover.relY
            }
            OpenUUNativeBridge.nativeSendMouseEvent(
                runtimeHandle,
                hitPopover.windowId,
                lx,
                ly,
                eventType,
                button,
                clickCount,
                mods
            )
            return
        }

        if (eventType == 1) {
            dragTargetWindowId = activeWindowIdAtomic
            dragTargetRelX = 0f
            dragTargetRelY = 0f
        }
        sendMouseLogical(px, py, eventType, button, clickCount, mods)
    }

    fun sendMouseLogical(
        x: Float,
        y: Float,
        eventType: Int,
        button: Int,
        clickCount: Int,
        modifiers: Int = _stickyModifiers.value
    ) {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0) return
        OpenUUNativeBridge.nativeSendMouseEvent(
            runtimeHandle,
            winId,
            x,
            y,
            eventType,
            button,
            clickCount,
            modifiers
        )
    }

    fun sendScrollNormalized(
        nx: Float,
        ny: Float,
        deltaX: Float,
        deltaY: Float,
        scrollPhase: Int = 0,
        momentumPhase: Int = 0,
        isContinuous: Boolean = true
    ) {
        if (runtimeHandle == 0L) return
        val (parentW, parentH) = currentLogicalSize()
        val rawPx = nx * parentW
        val rawPy = ny * parentH
        val px = nx.coerceIn(0f, 1f) * parentW
        val py = ny.coerceIn(0f, 1f) * parentH
        val mods = _stickyModifiers.value

        val hitPopover = _activePopovers.value.asReversed().firstOrNull { pop ->
            pop.width > 1f && pop.height > 1f &&
                rawPx >= pop.relX && rawPx <= pop.relX + pop.width &&
                rawPy >= pop.relY && rawPy <= pop.relY + pop.height
        }
        if (hitPopover != null) {
            OpenUUNativeBridge.nativeSendScrollEventPhased(
                runtimeHandle,
                hitPopover.windowId,
                rawPx - hitPopover.relX,
                rawPy - hitPopover.relY,
                deltaX,
                deltaY,
                isContinuous,
                mods,
                scrollPhase,
                momentumPhase
            )
            return
        }

        sendScrollLogical(px, py, deltaX, deltaY, isContinuous, mods, scrollPhase, momentumPhase)
    }

    fun sendScrollLogical(
        x: Float,
        y: Float,
        deltaX: Float,
        deltaY: Float,
        isContinuous: Boolean = true,
        modifiers: Int = _stickyModifiers.value,
        scrollPhase: Int = 0,
        momentumPhase: Int = 0
    ) {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0) return
        OpenUUNativeBridge.nativeSendScrollEventPhased(
            runtimeHandle,
            winId,
            x,
            y,
            deltaX,
            deltaY,
            isContinuous,
            modifiers,
            scrollPhase,
            momentumPhase
        )
    }

    fun sendKeyTap(keyCode: Int, explicitModifiers: Int? = null, isRepeat: Boolean = false) {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0) return
        val mods = explicitModifiers ?: _stickyModifiers.value
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, winId, keyCode, true, isRepeat, mods)
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, winId, keyCode, false, false, mods)
        if (!isRepeat && explicitModifiers == null && _stickyModifiers.value != 0) {
            _stickyModifiers.value = 0
        }
    }

    fun sendKeyEvent(keyCode: Int, isDown: Boolean, isRepeat: Boolean = false, explicitModifiers: Int? = null) {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0) return
        val mods = explicitModifiers ?: _stickyModifiers.value
        OpenUUNativeBridge.nativeSendKeyEvent(runtimeHandle, winId, keyCode, isDown, isRepeat, mods)
        if (!isDown && explicitModifiers == null && _stickyModifiers.value != 0) {
            _stickyModifiers.value = 0
        }
    }

    fun sendTextCommit(text: String) {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0 || text.isEmpty()) return
        OpenUUNativeBridge.nativeSendTextCommit(runtimeHandle, winId, text)
    }

    /**
     * Processes committed text directly from the mobile soft keyboard (IME) without requiring
     * a local staging input box:
     * - If sticky modifiers (⌘/⌃/⌥/⇧) are latched and a single ASCII char is typed, triggers the Mac shortcut.
     * - Routes Return/Enter, Tab, Backspace, and standalone Space to real Mac virtual key codes.
     * - Streams CJK/words/emoji/symbols directly via `sendTextCommit`.
     */
    fun handleDirectImeInput(rawText: String) {
        if (rawText.isEmpty()) return
        val activeMods = _stickyModifiers.value
        if (activeMods != 0 && rawText.length == 1) {
            val mapped = MacKeyCodes.asciiToKeyAndShift(rawText[0])
            if (mapped != null) {
                val (code, extraShift) = mapped
                sendKeyTap(code, activeMods or extraShift)
                _stickyModifiers.value = 0
                return
            }
        }
        if (rawText == " ") {
            sendKeyTap(MacKeyCodes.SPACE)
            return
        }

        val chunk = StringBuilder()
        fun flushChunk() {
            if (chunk.isNotEmpty()) {
                sendTextCommit(chunk.toString())
                chunk.setLength(0)
            }
        }

        var i = 0
        while (i < rawText.length) {
            when (val ch = rawText[i]) {
                '\r' -> {
                    flushChunk()
                    if (i + 1 < rawText.length && rawText[i + 1] == '\n') i++
                    sendKeyTap(MacKeyCodes.RETURN)
                }
                '\n', '\u0003' -> {
                    flushChunk()
                    sendKeyTap(MacKeyCodes.RETURN)
                }
                '\t' -> {
                    flushChunk()
                    sendKeyTap(MacKeyCodes.TAB)
                }
                '\b', '\u007F' -> {
                    flushChunk()
                    sendKeyTap(MacKeyCodes.DELETE)
                }
                else -> chunk.append(ch)
            }
            i++
        }
        flushChunk()
    }

    fun requestKeyframeNow() {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0) return
        OpenUUNativeBridge.nativeRequestKeyframe(runtimeHandle, winId)
    }

    fun resizeActiveWindow(width: Float, height: Float) {
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0 || width <= 0f || height <= 0f) return
        val rc = OpenUUNativeBridge.nativeSendResizeWindow(runtimeHandle, winId, width, height)
        if (rc == 0) {
            appendLog(L10n.t("vm.log_resize_ok", width.toInt(), height.toInt()))
        } else {
            appendLog(L10n.t("vm.log_resize_fail", rc))
        }
    }

    fun readLocalClipboardText(): String {
        return runCatching {
            val clip = clipboardManager?.primaryClip ?: return ""
            if (clip.itemCount <= 0) return ""
            clip.getItemAt(0)?.coerceToText(appContext)?.toString().orEmpty()
        }.getOrDefault("")
    }

    fun copyToLocalClipboard(label: String, text: String) {
        if (text.isEmpty()) return
        runCatching {
            clipboardManager?.setPrimaryClip(ClipData.newPlainText(label, text))
            appendLog(L10n.t("vm.log_copied", label))
        }
    }

    fun sendClipboardTextToHost(text: String) {
        if (BuildConfig.OPENUU_PLAY && !activeController()) return
        if (runtimeHandle == 0L || text.isEmpty()) return
        val hash = sha256Hex(text.toByteArray(Charsets.UTF_8))
        lastSyncedClipHash = hash
        OpenUUNativeBridge.nativeSendClipboardText(runtimeHandle, hash, text)
        appendLog(L10n.t("vm.log_clip_sent", text.length))
    }

    fun pushLocalClipboardToHost(silent: Boolean = false) {
        if (BuildConfig.OPENUU_PLAY && (silent || !activeController())) return
        if (runtimeHandle == 0L) return
        val text = runCatching {
            val clip = clipboardManager?.primaryClip ?: return
            if (clip.itemCount <= 0) return
            clip.getItemAt(0)?.coerceToText(appContext)?.toString().orEmpty()
        }.getOrDefault("")
        if (text.isEmpty()) return
        val hash = sha256Hex(text.toByteArray(Charsets.UTF_8))
        if (silent && hash == lastSyncedClipHash) return
        lastSyncedClipHash = hash
        OpenUUNativeBridge.nativeSendClipboardText(runtimeHandle, hash, text)
        if (!silent) {
            appendLog(L10n.t("vm.log_clip_pushed", text.length))
        }
    }

    fun sendPickedFileUri(uri: Uri) {
        val session = pendingFileSession
        pendingFileSession = null
        if (BuildConfig.OPENUU_PLAY && (session == null || session !== _connectionPhase.value)) return
        val winId = activeWindowIdAtomic
        if (runtimeHandle == 0L || winId == 0) {
            appendLog(L10n.t("vm.log_open_win_first"))
            return
        }
        viewModelScope.launch(Dispatchers.IO) {
            try {
                val filename = resolveDisplayName(uri) ?: "openuu-upload-${System.currentTimeMillis()}"
                val uploadDir = File(appContext.cacheDir, "uploads").apply { mkdirs() }
                val destFile = if (BuildConfig.OPENUU_PLAY) File.createTempFile("upload-", null, uploadDir)
                    else File(uploadDir, filename)
                appContext.contentResolver.openInputStream(uri)?.use { input ->
                    FileOutputStream(destFile).use { output ->
                        input.copyTo(output)
                    }
                } ?: run {
                    appendLog(L10n.t("vm.log_file_read_err"))
                    return@launch
                }
                val (lw, lh) = currentLogicalSize()
                val blobId = UUID.randomUUID().toString()
                if (BuildConfig.OPENUU_PLAY && (session !== _connectionPhase.value || winId != activeWindowIdAtomic)) {
                    destFile.delete()
                    return@launch
                }
                val rc = OpenUUNativeBridge.nativeSendFileBlob(
                    runtimeHandle,
                    winId,
                    lw / 2f,
                    lh / 2f,
                    blobId,
                    filename,
                    destFile.absolutePath
                )
                appendLog(if (rc == 0) L10n.t("vm.log_file_sent", filename) else L10n.t("vm.log_file_fail", rc))
            } catch (e: Throwable) {
                appendLog(L10n.t("vm.log_file_exc", e.message ?: ""))
            }
        }
    }

    private fun resolveDisplayName(uri: Uri): String? {
        appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) return cursor.getString(idx)
                }
            }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    // ---- Device Book & WAN Settings ----

    fun upsertDeviceBookEntry(entry: DeviceBookEntry) {
        _deviceBook.value = deviceBookRepo.upsert(entry)
        probeDeviceBookOnline()
    }

    fun deleteDeviceBookEntry(id: String) {
        _deviceBook.value = deviceBookRepo.delete(id)
    }

    fun toggleDeviceFavorite(id: String) {
        _deviceBook.value = deviceBookRepo.toggleFavorite(id)
    }

    fun probeDeviceBookOnline() {
        if (runtimeHandle == 0L) return
        val devices = _deviceBook.value
        if (devices.isEmpty()) return
        val arr = JSONArray()
        devices.forEach { d ->
            arr.put(JSONObject().apply {
                put("id", d.id)
                put("target", d.target)
            })
        }
        OpenUUNativeBridge.nativeProbeDevicesOnline(runtimeHandle, arr.toString())
    }

    fun saveWanConfig(config: WanConfig) {
        if (runtimeHandle == 0L || (BuildConfig.OPENUU_PLAY && config.forPlay() != config)) return
        val rc = OpenUUNativeBridge.nativeSetWanConfigJson(runtimeHandle, config.toJson())
        if (rc == 0) {
            refreshIdentityAndDeviceBook()
            appendLog(L10n.t("vm.log_wan_saved", config.coordUrl))
        } else {
            appendLog(L10n.t("vm.log_wan_fail", rc))
        }
    }

    fun removeTrustedPeer(deviceId: String) {
        if (runtimeHandle == 0L) return
        val rc = OpenUUNativeBridge.nativeRemoveTrustedPeer(runtimeHandle, deviceId)
        if (rc == 0) {
            refreshIdentityAndDeviceBook()
            appendLog(L10n.t("vm.log_trust_revoked", deviceId))
        }
    }

    fun clearLogs() {
        _logs.value = emptyList()
    }

    // ---- E2E Automated Self-Test Intent Hook ----

    fun handleE2EIntent(target: String, pin: String, appBundleId: String, autoTest: Boolean) {
        val cleanTarget = target.trim()
        if (cleanTarget.isEmpty()) return
        val resolvedApp = appBundleId.trim().ifEmpty { "com.tencent.xinWeChat" }
        if (_connectionPhase.value.isConnected) {
            disconnect()
        }
        e2eConfig = E2EConfig(
            target = cleanTarget,
            pin = pin.trim(),
            appBundleId = resolvedApp,
            autoTest = autoTest
        )
        if (autoTest) {
            _showDebugHud.value = true
        }
        Log.i(E2E_TAG, "CONNECTING target=$cleanTarget app=$resolvedApp autotest=$autoTest")
        appendLog("[E2E] CONNECTING target=$cleanTarget")
        _selectedTab.value = MainTab.REMOTE
        connectSmart(cleanTarget, OpenUUConstants.DEFAULT_PORT, pin.trim())
    }

    private fun checkAndRunE2EAutoTest(decodedFrames: Long) {
        val cfg = e2eConfig ?: return
        if (!cfg.autoTest || cfg.autoTestSent || decodedFrames < 5L) return
        synchronized(cfg) {
            if (cfg.autoTestSent) return
            cfg.autoTestSent = true
        }
        viewModelScope.launch(Dispatchers.IO) {
            val winId = activeWindowIdAtomic
            Log.i(E2E_TAG, "DISPATCHING_AUTOTEST winId=$winId decoded_frames=$decodedFrames")
            // 1. Mouse left-click at (480, 300)
            sendMouseLogical(480f, 300f, 0, 0, 0, 0)
            delay(30)
            sendMouseLogical(480f, 300f, 1, 0, 1, 0)
            delay(30)
            sendMouseLogical(480f, 300f, 2, 0, 1, 0)
            delay(40)
            // 1b. Mouse drag sequence (event_type=3)
            sendMouseLogical(420f, 260f, 0, 0, 0, 0)
            delay(20)
            sendMouseLogical(420f, 260f, 1, 0, 1, 0)
            delay(20)
            sendMouseLogical(470f, 285f, 3, 0, 1, 0)
            delay(20)
            sendMouseLogical(520f, 310f, 3, 0, 1, 0)
            delay(20)
            sendMouseLogical(520f, 310f, 2, 0, 1, 0)
            delay(40)
            // 1c. Mouse right-click (button=1)
            sendMouseLogical(500f, 320f, 0, 1, 0, 0)
            delay(20)
            sendMouseLogical(500f, 320f, 1, 1, 1, 0)
            delay(20)
            sendMouseLogical(500f, 320f, 2, 1, 1, 0)
            delay(50)
            // 2. Scroll at (480, 300), dy=-120
            sendScrollLogical(480f, 300f, 0f, -120f, true, 0)
            delay(50)
            // 3. Text commit
            sendTextCommit("你好，OpenUU 安卓端！")
            delay(50)
            // 4. Cmd+C (keyCode=8, modifiers=8)
            sendKeyTap(MacKeyCodes.C, MacModifiers.COMMAND)
            delay(50)
            // 5. Clipboard text
            sendClipboardTextToHost("Hello from Android E2E")
            Log.i(E2E_TAG, "E2E_ALL_SENT decoded_frames=$decodedFrames")
            appendLog("[E2E] E2E_ALL_SENT decoded_frames=$decodedFrames")
        }
    }

    // ---- NativeCallbackListener ----

    override fun onControl(json: String) {
        val evt = ControlEvent.parse(json)
        viewModelScope.launch(Dispatchers.Main.immediate) {
            when (evt) {
                is ControlEvent.LinkQuality -> {
                    val peerOs = evt.peerOs.trim().lowercase()
                    if (peerOs.isNotEmpty() && peerOs != _remotePeerOs.value) {
                        _remotePeerOs.value = peerOs
                        if (!userOverrodeTouchModeInSession) {
                            _touchMode.value = if (peerOs == "android") {
                                TouchMode.DIRECT_TOUCH
                            } else {
                                TouchMode.fromPref(
                                    audioPrefs.getString("default_touch_mode", TouchMode.SNUG_TOUCH.prefValue)
                                )
                            }
                        }
                        if (peerOs != "android" && _touchMode.value == TouchMode.SNUG_TOUCH) {
                            syncMobileViewportToHost(force = true)
                        }
                    }
                    linkTransport = evt.linkTransport
                    _linkMode.value = evt.linkMode
                    _linkRttMs.value = evt.rttMs
                    if (linkTransport == "tailscale_system") {
                        routeOptimization.reset()
                    } else if (_connectionPhase.value.isConnected) {
                        routeOptimization.onLinkMode(evt.linkMode)
                    }
                    refreshLocalizedLinkBadge()
                    if (_streamQualityPreset.value == StreamQualityPreset.AUTO) {
                        syncStreamQualityToHost(force = false)
                    }
                }
                is ControlEvent.ListAppsResp -> {
                    _remoteApps.value = evt.apps
                    syncFontZoomStateForWindow(_selectedWindowId.value)
                    decodeAppIconsAsync(evt.apps)
                    Log.i(E2E_TAG, "list_apps_resp count=${evt.apps.size}")
                    val cfg = e2eConfig
                    if (cfg != null && !cfg.openedApp) {
                        cfg.openedApp = true
                        Log.i(E2E_TAG, "LIST_APPS_RECEIVED count=${evt.apps.size} opening=${cfg.appBundleId}")
                        _selectedTab.value = MainTab.REMOTE
                        openRemoteApp(cfg.appBundleId, cfg.appBundleId)
                    }
                }
                is ControlEvent.WindowTopology -> {
                    val items = evt.windows
                    _remoteWindows.value = items
                    Log.i(
                        E2E_TAG,
                        "window_topology ids=${items.joinToString(",") { it.windowId.toString() }}"
                    )
                    val normals = items.filter { it.kind != 2 }
                    val newlyOpened = normals.filter { it.windowId !in knownNormalWindowIds }
                    val hadPrior = hadPriorTopology && knownNormalWindowIds.isNotEmpty()
                    knownNormalWindowIds.clear()
                    normals.forEach { knownNormalWindowIds.add(it.windowId) }
                    if (normals.isNotEmpty()) {
                        hadPriorTopology = true
                    }

                    val curSelected = _selectedWindowId.value
                    val fullDesktopItem = normals.firstOrNull { it.windowId == OpenUUConstants.FULL_DESKTOP_WINDOW_ID }
                    if (pendingFullDesktopSelect && fullDesktopItem != null) {
                        pendingFullDesktopSelect = false
                        userPausedAtLauncher = false
                        if (curSelected != 0 && curSelected != fullDesktopItem.windowId && normals.any { it.windowId == curSelected }) {
                            windowHistory.remove(curSelected)
                            windowHistory.addLast(curSelected)
                        }
                        selectRemoteWindow(fullDesktopItem.windowId)
                        _proactiveTabRevealTick.value = _proactiveTabRevealTick.value + 1L
                    } else if (hadPrior && newlyOpened.isNotEmpty()) {
                        userPausedAtLauncher = false
                        val targetNew = newlyOpened.last()
                        if (curSelected != 0 && curSelected != targetNew.windowId && normals.any { it.windowId == curSelected }) {
                            windowHistory.remove(curSelected)
                            windowHistory.addLast(curSelected)
                        }
                        selectRemoteWindow(targetNew.windowId)
                        val seq = ++windowNoticeSeq
                        _windowSwitchNotice.value = L10n.t("vm.notice_new_win", targetNew.displayTitle)
                        viewModelScope.launch {
                            delay(2400L)
                            if (windowNoticeSeq == seq) {
                                _windowSwitchNotice.value = null
                            }
                        }
                        _proactiveTabRevealTick.value = _proactiveTabRevealTick.value + 1L
                    } else if (normals.isNotEmpty() && ((curSelected == 0 && !userPausedAtLauncher) || (curSelected != 0 && normals.none { it.windowId == curSelected }))) {
                        var fallback: WindowTopologyItem? = null
                        while (windowHistory.isNotEmpty()) {
                            val prevId = windowHistory.removeLast()
                            val match = normals.firstOrNull { it.windowId == prevId }
                            if (match != null) {
                                fallback = match
                                break
                            }
                        }
                        val chosen = fallback ?: normals.firstOrNull { it.kind == 0 } ?: normals.first()
                        selectRemoteWindow(chosen.windowId)
                    } else if (normals.isEmpty() && curSelected != 0) {
                        userPausedAtLauncher = false
                        resetMainStream(0)
                        _showAppLauncher.value = true
                    }
                    recomputeWindowBuckets(items, _selectedWindowId.value)
                }
                is ControlEvent.Cursor -> {
                    _cursorKind.value = evt.kind.ifBlank { "arrow" }
                }
                is ControlEvent.ClipboardSync -> {
                    if (BuildConfig.OPENUU_PLAY && !activeController()) return@launch
                    if (evt.clipKind == 0 && evt.text.isNotEmpty() && evt.contentHash != lastSyncedClipHash) {
                        lastSyncedClipHash = evt.contentHash
                        runCatching {
                            clipboardManager?.setPrimaryClip(ClipData.newPlainText("OpenUU", evt.text))
                            appendLog(L10n.t("vm.log_clip_recv", evt.text.length))
                        }
                    }
                }
                is ControlEvent.Notification -> {
                    val banner = RemoteNotificationBanner(
                        appBundleId = evt.appBundleId,
                        title = evt.title.ifBlank { evt.appBundleId },
                        subtitle = evt.subtitle,
                        body = evt.body
                    )
                    _notificationBanner.value = banner
                    viewModelScope.launch {
                        delay(4500L)
                        if (_notificationBanner.value?.id == banner.id) {
                            _notificationBanner.value = null
                        }
                    }
                }
                is ControlEvent.BadgeUpdate -> {
                    appendLog(L10n.t("vm.log_badge", evt.appBundleId, evt.badgeText))
                }
                is ControlEvent.FileDrop -> {
                    appendLog(L10n.t("vm.log_file_recv", evt.localPath))
                }
                else -> {}
            }
        }
    }

    override fun onVideo(
        codec: Int,
        flags: Int,
        windowId: Int,
        timestampUs: Long,
        width: Int,
        height: Int,
        data: ByteArray
    ) {
        val isPopover = popoverDecoders.containsKey(windowId) ||
            _remoteWindows.value.any { it.windowId == windowId && it.kind == 2 }
        if (isPopover) {
            getOrCreatePopoverDecoder(windowId).submitFrame(codec, flags, timestampUs, width, height, data)
            return
        }
        val autoSelect = synchronized(pendingFramesLock) {
            val select = activeWindowIdAtomic == 0 && windowId != 0 && !userPausedAtLauncher
            if (select) activeWindowIdAtomic = windowId
            if (windowId == activeWindowIdAtomic) {
                videoDecoder.submitFrame(codec, flags, timestampUs, width, height, data)
            } else if (windowId != 0) {
                // Video can arrive before window topology on another QUIC stream.
                bufferPendingWindowFrame(windowId, codec, flags, timestampUs, width, height, data)
            }
            select
        }
        if (autoSelect) {
            viewModelScope.launch(Dispatchers.Main.immediate) {
                if (activeWindowIdAtomic != windowId || userPausedAtLauncher) return@launch
                _selectedWindowId.value = windowId
                _showAppLauncher.value = false
                recomputeWindowBuckets(_remoteWindows.value, windowId)
                syncMobileViewportToHost(force = true, targetWindowOverride = windowId)
            }
        }
    }

    override fun onAudio(
        codec: Int,
        flags: Int,
        channels: Int,
        sampleRate: Int,
        timestampUs: Long,
        data: ByteArray
    ) {
        if (!_remoteAudioEnabled.value) return
        audioPlayer.submitFrame(codec, flags, channels, sampleRate, timestampUs, data)
    }

    override fun onStatus(msg: String) {
        Log.i(TAG, "status: $msg")
        viewModelScope.launch(Dispatchers.Main.immediate) {
            val localizedMsg = L10n.translateCoreMessage(msg)
            _statusMessage.value = localizedMsg
            appendLog(localizedMsg)
            when {
                msg.startsWith("connected to host:") -> {
                    val hostName = msg.removePrefix("connected to host:")
                        .substringBefore(" (")
                        .trim()
                        .ifEmpty { "Mac" }
                    _connectionPhase.value = ConnectionPhase.Connected(hostName)
                    audioPlayer.setMuted(!_remoteAudioEnabled.value)
                    if (runtimeHandle != 0L) {
                        OpenUUNativeBridge.nativeSendAudioControl(
                            runtimeHandle,
                            _remoteAudioEnabled.value,
                            _muteHostAudio.value
                        )
                    }
                    syncStreamQualityToHost(force = true)
                    refreshIdentityAndDeviceBook()
                    refreshRemoteApps()
                    _selectedTab.value = MainTab.REMOTE
                    if (e2eConfig != null) {
                        Log.i(E2E_TAG, "CONNECTED host=$hostName")
                    }
                }
                msg.startsWith("connect failed:") -> {
                    val rawReason = msg.removePrefix("connect failed:").trim()
                    val reason = L10n.translateCoreMessage(rawReason)
                    val isAuthRejected = rawReason.contains("设备代码不存在或访问密码错误")
                    resetSessionState()
                    _connectionPhase.value = ConnectionPhase.Error(reason, isAuthRejected = isAuthRejected)
                    if (e2eConfig != null) {
                        Log.e(E2E_TAG, "CONNECT_FAILED reason=$rawReason")
                    }
                }
                msg.contains("disconnected") -> {
                    resetSessionState()
                    _connectionPhase.value = ConnectionPhase.Idle
                }
                else -> {
                    if (_connectionPhase.value.isConnecting) {
                        _connectionPhase.value = ConnectionPhase.Connecting(localizedMsg)
                    }
                }
            }
        }
    }

    override fun onProbeResult(json: String) {
        val parsed = DeviceProbeResult.parseList(json)
        viewModelScope.launch(Dispatchers.Main.immediate) {
            val merged = _probeResults.value.toMutableMap()
            parsed.forEach { merged[it.id] = it }
            _probeResults.value = merged
        }
    }

    private fun decodeAppIconsAsync(apps: List<RemoteAppSummary>) {
        viewModelScope.launch(Dispatchers.Default) {
            val map = _appIcons.value.toMutableMap()
            var changed = false
            for (app in apps) {
                if (app.iconPngB64.isBlank() || map.containsKey(app.bundleId)) continue
                try {
                    val raw = Base64.decode(app.iconPngB64, Base64.DEFAULT)
                    val bmp = BitmapFactory.decodeByteArray(raw, 0, raw.size)
                    if (bmp != null) {
                        map[app.bundleId] = bmp.asImageBitmap()
                        changed = true
                    }
                } catch (_: Throwable) {
                }
            }
            if (changed) {
                _appIcons.value = map
            }
        }
    }

    private fun appendLog(line: String) {
        val ts = SimpleDateFormat("HH:mm:ss", Locale.getDefault()).format(Date())
        val entry = "[$ts] $line"
        val updated = (_logs.value + entry).takeLast(MAX_LOGS)
        _logs.value = updated
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { "%02x".format(it) }
    }

    override fun onCleared() {
        super.onCleared()
        runCatching {
            clipboardListener?.let { clipboardManager?.removePrimaryClipChangedListener(it) }
        }
        runCatching {
            networkCallback?.let { connectivityManager?.unregisterNetworkCallback(it) }
            networkCallback = null
        }
        runCatching {
            nsdDiscoveryListener?.let { nsdManager?.stopServiceDiscovery(it) }
            nsdDiscoveryListener = null
            nsdResolveQueue.close()
        }
        releaseAllPopoverDecoders()
        videoDecoder.release()
        audioPlayer.release()
        if (runtimeHandle != 0L) {
            val handle = runtimeHandle
            runtimeHandle = 0L
            OpenUUNativeBridge.nativeDestroyRuntime(handle)
        }
        runCatching {
            if (multicastLock?.isHeld == true) {
                multicastLock?.release()
            }
        }
    }
}
