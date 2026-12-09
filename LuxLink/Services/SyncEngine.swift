import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import Observation
import ServiceManagement

/// 软件黑屏模式枚举（完全采用安全窗口遮罩，不使用有固件风险的 VCP 0xD6）
public enum BlackOutMode: String, Equatable, Sendable {
    case none
    case externalOnly
    case builtInOnly
    case cleaningAll
}

/// 核心业务协调引擎：串联双屏同步、昼夜定时曲线、全维 DDC 控制、Gamma 软件护眼、系统显示联动、预设管理与拓扑配置
@MainActor
@Observable
public final class SyncEngine {
    private static let syncModeKey = "LuxLink.syncMode.v1"
    private static let scheduleKey = "LuxLink.schedule.v1"
    private static let linkContrastKey = "LuxLink.linkContrast.v1"
    nonisolated static let forceSoftwareDimmingKey = "LuxLink.forceSoftwareDimming.v1"
    private static let subZeroDimmingKey = "LuxLink.subZeroDimming.v1"
    private static let nightModeEnabledKey = "LuxLink.nightModeEnabled.v1"
    private static let nightModeWarmthKey = "LuxLink.nightModeWarmth.v1"
    private static let applyGammaAllKey = "LuxLink.applyGammaAll.v1"
    private static let transitionEasingKey = "LuxLink.transitionEasing.v1"
    private static let transitionSpeedKey = "LuxLink.transitionSpeed.v1"
    private static let dualScreenOSDKey = "LuxLink.dualScreenOSD.v1"
    private static let suppressSystemOSDKey = "LuxLink.suppressSystemOSD.v1"
    private static let pollingIntervalKey = "LuxLink.pollingIntervalMs.v1"
    private static let ddcWriteIntervalKey = "LuxLink.ddcWriteIntervalMs.v1"
    private static let subZeroStepKey = "LuxLink.subZeroStepPercent.v1"
    private static let osdHideDelayKey = "LuxLink.osdHideDelaySeconds.v1"
    private static let menuBarConfigKey = "LuxLink.menuBarConfiguration.v1"
    private static let inputSourceVisibilityKey = "LuxLink.hiddenInputSources.v1"
    private static let lastSavedConfigDateKey = "LuxLink.lastSavedConfigDate.v1"
    nonisolated public static let cliNotificationName = Notification.Name("com.local.LuxLink.cliCommand")
    nonisolated public static let openMainSettingsNotificationName = Notification.Name("com.local.LuxLink.openMainSettings")

    public let calibrationStore: CalibrationStore
    public let presetStore: PresetStore
    private let userDefaults: UserDefaults
    private let displayProfiles: DisplayProfileStore
    let externalGroup: ExternalBrightnessGroup
    private(set) var primaryTopologyID: CGDirectDisplayID?
    private var primaryProfileKey: String?
    private var isLoadingProfile = false
    private(set) var groupBrightness = 50
    private(set) var automaticHoldUntil: Date?
    private var automaticHoldTask: Task<Void, Never>?
    private var needsAutomaticResume = false
    private var pendingPrimaryBrightnessRestore: CGDirectDisplayID?
    private(set) var guidedCalibrationDisplayID: CGDirectDisplayID?
    private var calibrationStart: (builtIn: Float, virtual: Float, external: Int, preview: Bool, anchor: Float?)?

    var isAutomaticDimmingPaused: Bool { automaticHoldUntil != nil }
    private var allowsAutomaticDimming: Bool {
        !isAutomaticDimmingPaused && guidedCalibrationDisplayID == nil && !isDisplaysAsleep
    }
    private var automaticBrightnessSource: Float? {
        !isStarted || topologyItems.contains(where: \.isBuiltIn) ? effectiveBuiltInBrightness : nil
    }
    var primaryBrightnessProfile: DisplayBrightnessProfile {
        primaryProfileKey.flatMap(displayProfiles.profile(for:)) ?? DisplayBrightnessProfile()
    }
    private let brightnessMonitor: BrightnessMonitor
    private let ddcController: DDCController
    private let visualController: DisplayVisualController
    private let systemBridge: SystemBrightnessBridge
    private let blackOutManager: BlackOutOverlayManager
    private let osdController: BrightnessOSDController
    private var hotkeyMonitor: SubZeroHotkeyMonitor?

    // MARK: - 同步模式与定时曲线

    public var syncMode: SyncMode {
        didSet {
            userDefaults.set(syncMode.rawValue, forKey: Self.syncModeKey)
            guard !isLoadingProfile else { return }
            updatePrimaryProfile {
                $0.mode = syncMode
                if syncMode == .manual { $0.lastBrightness = unifiedExternalBrightness }
            }
            hasManualPreviewAdjustment = false
            updateClockTimer()
            if syncMode == .synced {
                syncCurrentBrightnessToExternal(force: true)
            } else if syncMode == .clock {
                applyClockSchedule(force: true)
            } else {
                cancelBrightnessRamp(at: Double(unifiedExternalBrightness))
            }
        }
    }

    /// 兼容顶部快速总开关（开启=双屏联动，关闭=纯手动）
    public var isSyncEnabled: Bool {
        get { syncMode != .manual }
        set { syncMode = newValue ? .synced : .manual }
    }

    public var schedule: BrightnessSchedule {
        didSet {
            if let data = try? JSONEncoder().encode(schedule) {
                userDefaults.set(data, forKey: Self.scheduleKey)
            }
            if syncMode == .clock && !isLoadingProfile {
                applyClockSchedule(force: true)
            }
        }
    }

    // MARK: - 亮度与全维 DDC 硬件状态

    public private(set) var builtInBrightness: Float = 0.5
    /// 当内置屏硬件到达 0% 后继续按降低亮度时，虚拟内置刻度步入负区间 (-0.85...0.0)
    public private(set) var virtualSubZeroBuiltIn: Float = 0.0
    /// 综合有效内置屏亮度（-0.85...1.0）：正值为硬件背光，负值为零下压暗深度
    public var effectiveBuiltInBrightness: Float {
        builtInBrightness > 0.005 ? builtInBrightness : virtualSubZeroBuiltIn
    }

    public var externalBrightness: Int = 50
    /// 外接屏综合亮度（-85...100），按连接状态使用硬件背光或软件调光
    public var unifiedExternalBrightness: Int = 50
    public var externalContrast: Int = 75
    public var externalVolume: Int = 50
    public var externalInputSource: Int?
    public var externalColorGain: HardwareColorGain = HardwareColorGain()

    public var linkContrastToBrightness: Bool {
        didSet {
            userDefaults.set(linkContrastToBrightness, forKey: Self.linkContrastKey)
        }
    }

    /// 亮度过渡缓动曲线（缓入缓出 / 快起缓停 / 线性）
    public var transitionEasing: TransitionEasing {
        didSet {
            userDefaults.set(transitionEasing.rawValue, forKey: Self.transitionEasingKey)
        }
    }

    /// 亮度过渡缓冲速度（关闭 / 快速 / 标准 / 柔和）
    public var transitionSpeed: TransitionSpeed {
        didSet {
            userDefaults.set(transitionSpeed.rawValue, forKey: Self.transitionSpeedKey)
        }
    }

    public private(set) var isDraggingExternalSlider: Bool = false
    public private(set) var hasManualPreviewAdjustment: Bool = false
    public private(set) var connectedDisplay: ExternalDisplayInfo?
    public private(set) var softwareBrightnessDisplay: DisplayTopologyItem?
    public private(set) var topologyItems: [DisplayTopologyItem] = []
    private var suspendedDesktopDisplays: [DisplayTopologyService.RecoveryIdentity] = []
    private(set) var isConfiguringInternalOnly = false
    var hasSuspendedDesktopDisplays: Bool { !suspendedDesktopDisplays.isEmpty }
    var canToggleInternalOnly: Bool {
        guard !isConfiguringInternalOnly else { return false }
        if hasSuspendedDesktopDisplays { return true }
        return DisplayTopologyService.supportsInternalOnlyMode
            && topologyItems.contains(where: \.isBuiltIn)
            && topologyItems.contains(where: { !$0.isBuiltIn })
            && !topologyItems.contains(where: \.isMirrored)
    }


    public var canAdjustExternalBrightness: Bool {
        softwareBrightnessDisplay != nil || (!forceSoftwareDimming && connectedDisplay != nil)
    }
    public var externalBrightnessDisplayName: String? { connectedDisplay?.displayName ?? softwareBrightnessDisplay?.name }

    // MARK: - 软件调光、夜间护眼、系统状态与特殊模式

    var forceSoftwareDimming: Bool {
        didSet {
            guard forceSoftwareDimming != oldValue else { return }
            userDefaults.set(forceSoftwareDimming, forKey: Self.forceSoftwareDimmingKey)
            if isStarted { refreshConnectionNow() }
        }
    }

    public var subZeroDimming: Int {
        didSet {
            let limit = max(0, -primaryBrightnessProfile.minimumBrightness)
            let clamped = subZeroDimming.clamped(to: 0...limit)
            if subZeroDimming != clamped { subZeroDimming = clamped }
            userDefaults.set(clamped, forKey: Self.subZeroDimmingKey)
            if externalBrightness == 0 && !isUpdatingUnifiedInternally {
                unifiedExternalBrightness = -clamped
                if syncMode == .manual && !isLoadingProfile && guidedCalibrationDisplayID == nil {
                    updatePrimaryProfile { $0.lastBrightness = -clamped }
                }
            }
            applyCurrentVisualGamma()
        }
    }
    private var isUpdatingUnifiedInternally = false

    public var isNightModeEnabled: Bool {
        didSet {
            if isNightModeEnabled && nightModeWarmth == 0 {
                nightModeWarmth = 55
            }
            userDefaults.set(isNightModeEnabled, forKey: Self.nightModeEnabledKey)
            applyCurrentVisualGamma()
        }
    }

    public var nightModeWarmth: Int {
        didSet {
            let clamped = nightModeWarmth.clamped(to: 0...100)
            if nightModeWarmth != clamped { nightModeWarmth = clamped }
            userDefaults.set(clamped, forKey: Self.nightModeWarmthKey)
            applyCurrentVisualGamma()
        }
    }

    public var applyGammaToAllDisplays: Bool {
        didSet {
            userDefaults.set(applyGammaToAllDisplays, forKey: Self.applyGammaAllKey)
            visualController.restoreSystemGamma()
            applyCurrentVisualGamma()
        }
    }

    public private(set) var isNightShiftSupported = false
    public private(set) var isTrueToneSupported = false
    public private(set) var isSystemAdaptiveSupported = false
    public var isNightShiftEnabled = false
    public var isTrueToneEnabled = false
    public var isSystemAdaptiveEnabled = false

    public private(set) var isFacelightActive = false
    public private(set) var activeBlackOutMode: BlackOutMode = .none

    /// 是否在调节亮度时同步在所有显示器顶部弹出亮度提示条（默认开启）
    public var isDualScreenOSDEnabled: Bool {
        didSet {
            userDefaults.set(isDualScreenOSDEnabled, forKey: Self.dualScreenOSDKey)
            refreshNativeBrightnessKeyInterception()
            if !isDualScreenOSDEnabled {
                osdController.hideImmediately()
            }
        }
    }

    /// 使用 LuxLink 的亮度提示条替代系统亮度提示。
    public var suppressSystemOSDWhenActive: Bool {
        didSet {
            userDefaults.set(suppressSystemOSDWhenActive, forKey: Self.suppressSystemOSDKey)
            refreshNativeBrightnessKeyInterception()
        }
    }

    private(set) var hasNativeBrightnessKeyAccess = false
    private(set) var isNativeBrightnessKeyInterceptionActive = false

    func requestNativeBrightnessKeyAccess() {
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
            AXIsProcessTrustedWithOptions(options as CFDictionary)
        }
        refreshNativeBrightnessKeyInterception()
    }

    /// 顶部双屏亮度条自动隐藏停留时长（秒，0.8 ~ 4.0）
    public var osdHideDelaySeconds: Double {
        didSet {
            let clamped = min(max(osdHideDelaySeconds, 0.8), 4.0)
            if abs(osdHideDelaySeconds - clamped) > 0.001 {
                osdHideDelaySeconds = clamped
            }
            userDefaults.set(clamped, forKey: Self.osdHideDelayKey)
        }
    }

    /// 内置屏幕亮度轮询周期（毫秒，100 ~ 500）
    public var pollingIntervalMs: Int {
        didSet {
            let clamped = pollingIntervalMs.clamped(to: 100...500)
            if pollingIntervalMs != clamped { pollingIntervalMs = clamped }
            userDefaults.set(clamped, forKey: Self.pollingIntervalKey)
            if isStarted {
                brightnessMonitor.updatePollingInterval(Double(clamped) / 1000.0)
            }
        }
    }

    /// DDC I2C 总线最小写入节流间隔（毫秒，80 ~ 200，硬件安全下限 80ms）
    public var ddcWriteIntervalMs: Int {
        didSet {
            let clamped = ddcWriteIntervalMs.clamped(to: 80...200)
            if ddcWriteIntervalMs != clamped { ddcWriteIntervalMs = clamped }
            userDefaults.set(clamped, forKey: Self.ddcWriteIntervalKey)
            ddcController.setMinimumWriteInterval(Double(clamped) / 1000.0)
            externalGroup.setWriteInterval(Double(clamped) / 1000.0)
        }
    }

    /// 零下软件压暗每次步进百分比（2% ~ 15%，默认 6%）
    public var subZeroStepPercent: Int {
        didSet {
            let clamped = subZeroStepPercent.clamped(to: 2...15)
            if subZeroStepPercent != clamped { subZeroStepPercent = clamped }
            userDefaults.set(clamped, forKey: Self.subZeroStepKey)
        }
    }

    /// 状态栏弹出面板组件显隐及排列配置（可在主设置中自由调整）
    public var menuBarConfiguration: MenuBarConfiguration {
        didSet {
            if let data = try? JSONEncoder().encode(menuBarConfiguration) {
                userDefaults.set(data, forKey: Self.menuBarConfigKey)
            }
        }
    }

    private(set) var inputSourceVisibility: InputSourceVisibility {
        didSet {
            userDefaults.set(inputSourceVisibility.hiddenCodes, forKey: Self.inputSourceVisibilityKey)
        }
    }

    func setInputSourceVisible(_ option: InputSourceOption, visible: Bool) {
        inputSourceVisibility.setVisible(visible, for: option)
    }

    /// 最近一次用户手动点击保存或导出配置的时间
    public private(set) var lastSavedConfigDate: Date?

    // MARK: - 状态与系统服务

    public private(set) var statusNote: String?

    func clearStatusNote() {
        statusNote = nil
    }
    public private(set) var lastSyncedBrightness: Int?
    public private(set) var lastSyncDate: Date?
    public var isLaunchAtLoginEnabled: Bool = false

    private var reconnectWorkItem: DispatchWorkItem?
    private var pendingReconnectReason: DisplayDiagnostics.ReconnectReason = .manual
    private var connectionProbeTimeout: Task<Void, Never>?
    private var connectionRevision = 0
    private var isInspectingConnection = false
    private let observerBag = WorkspaceObserverBag()
    private var manualPreviewBuiltInAnchor: Float?
    private var lastErrorReconnectTime: Date?
    let wledDisplayPower = WLEDDisplayPower()
    private var isDisplaysAsleep = false

    func setWLEDDisplayPowerEnabled(_ enabled: Bool) {
        var count: UInt32 = 0
        var currentPower: Bool?
        if CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 {
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
            if CGGetOnlineDisplayList(count, &displays, &count) == .success, count > 0 {
                currentPower = displays.prefix(Int(count)).contains { CGDisplayIsAsleep($0) == 0 }
            }
        }
        wledDisplayPower.setEnabled(enabled, currentPower: currentPower)
    }
    private var isStarted = false
    private var shouldShowOSDOnCurrentRamp = false
    private var facelightSnapshot: (syncMode: SyncMode, brightness: Int, subZero: Int, nightEnabled: Bool)?

    // 平滑过渡动画状态机
    private var brightnessRamp = BrightnessRampState()
    private var currentAnimatedBrightness: Double = 50.0
    private var lastScheduledBrightnessTarget: Int?
    private var subZeroRamp = BrightnessRampState()
    private var warmthRamp = BrightnessRampState()
    private var currentAnimatedSubZero: Double = 0.0
    private var currentAnimatedWarmth: Double = 0.0

    public init(
        calibrationStore: CalibrationStore = CalibrationStore(),
        presetStore: PresetStore = PresetStore(),
        brightnessMonitor: BrightnessMonitor = BrightnessMonitor(),
        ddcController: DDCController = DDCController(),
        userDefaults: UserDefaults = .standard
    ) {
        self.calibrationStore = calibrationStore
        self.presetStore = presetStore
        self.userDefaults = userDefaults
        self.inputSourceVisibility = InputSourceVisibility(
            hiddenCodes: userDefaults.array(forKey: Self.inputSourceVisibilityKey) as? [Int] ?? []
        )
        let profiles = DisplayProfileStore(defaults: userDefaults)
        self.displayProfiles = profiles
        self.externalGroup = ExternalBrightnessGroup(profiles: profiles)
        self.brightnessMonitor = brightnessMonitor
        self.ddcController = ddcController
        self.visualController = DisplayVisualController()
        self.systemBridge = SystemBrightnessBridge()
        self.blackOutManager = BlackOutOverlayManager()
        self.osdController = BrightnessOSDController()

        let storedOSD = userDefaults.object(forKey: Self.dualScreenOSDKey) as? Bool
        self.isDualScreenOSDEnabled = storedOSD ?? true

        let storedSuppress = userDefaults.object(forKey: Self.suppressSystemOSDKey) as? Bool
        self.suppressSystemOSDWhenActive = storedSuppress ?? true

        let storedHideDelay = userDefaults.object(forKey: Self.osdHideDelayKey) as? Double ?? 1.55
        self.osdHideDelaySeconds = min(max(storedHideDelay, 0.8), 4.0)

        let storedPolling = userDefaults.object(forKey: Self.pollingIntervalKey) as? Int ?? 150
        self.pollingIntervalMs = storedPolling.clamped(to: 100...500)

        let storedDDCInterval = userDefaults.object(forKey: Self.ddcWriteIntervalKey) as? Int ?? 80
        self.ddcWriteIntervalMs = storedDDCInterval.clamped(to: 80...200)

        let storedStep = userDefaults.object(forKey: Self.subZeroStepKey) as? Int ?? 6
        self.subZeroStepPercent = storedStep.clamped(to: 2...15)

        if let data = userDefaults.data(forKey: Self.menuBarConfigKey),
           let decodedMenu = try? JSONDecoder().decode(MenuBarConfiguration.self, from: data) {
            self.menuBarConfiguration = decodedMenu
        } else {
            self.menuBarConfiguration = .preset(.simplified)
        }

        if let savedTs = userDefaults.object(forKey: Self.lastSavedConfigDateKey) as? Double {
            self.lastSavedConfigDate = Date(timeIntervalSince1970: savedTs)
        }

        let defaults = userDefaults
        if let rawMode = defaults.string(forKey: Self.syncModeKey),
           let mode = SyncMode(rawValue: rawMode) {
            self.syncMode = mode
        } else {
            self.syncMode = .synced
        }

        if let data = defaults.data(forKey: Self.scheduleKey),
           let decoded = try? JSONDecoder().decode(BrightnessSchedule.self, from: data) {
            self.schedule = decoded
        } else {
            self.schedule = .default
        }

        self.linkContrastToBrightness = defaults.bool(forKey: Self.linkContrastKey)
        self.forceSoftwareDimming = defaults.bool(forKey: Self.forceSoftwareDimmingKey)
        if let rawEasing = defaults.string(forKey: Self.transitionEasingKey),
           let easing = TransitionEasing(rawValue: rawEasing) {
            self.transitionEasing = easing
        } else {
            self.transitionEasing = .easeInOut
        }
        if let rawSpeed = defaults.string(forKey: Self.transitionSpeedKey),
           let speed = TransitionSpeed(rawValue: rawSpeed) {
            self.transitionSpeed = speed
        } else {
            self.transitionSpeed = .balanced
        }

        self.subZeroDimming = defaults.integer(forKey: Self.subZeroDimmingKey).clamped(to: 0...85)
        self.isNightModeEnabled = defaults.bool(forKey: Self.nightModeEnabledKey)
        let storedWarmth = defaults.object(forKey: Self.nightModeWarmthKey) as? Int ?? 55
        self.nightModeWarmth = storedWarmth.clamped(to: 0...100)
        self.applyGammaToAllDisplays = defaults.bool(forKey: Self.applyGammaAllKey)
        self.unifiedExternalBrightness = self.subZeroDimming > 0 ? -self.subZeroDimming : 50
        self.externalBrightness = max(0, self.unifiedExternalBrightness)
        self.currentAnimatedBrightness = Double(self.unifiedExternalBrightness)
        self.currentAnimatedSubZero = Double(self.subZeroDimming)
        self.currentAnimatedWarmth = self.isNightModeEnabled ? Double(self.nightModeWarmth) : 0.0
        self.isLaunchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
        self.ddcController.setMinimumWriteInterval(Double(self.ddcWriteIntervalMs) / 1000.0)
    }

    deinit {
        CGDisplayRemoveReconfigurationCallback(displayReconfigCallback, Unmanaged.passUnretained(self).toOpaque())
    }

    /// 启动监控、DDC 探测、系统事件监听及 CLI 通知通道
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        ddcController.onTransportError = { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleTransportError()
            }
        }

        if let currentBuiltIn = brightnessMonitor.readBuiltInBrightness() {
            builtInBrightness = currentBuiltIn
        }

        brightnessMonitor.startMonitoring(
            interval: Double(pollingIntervalMs) / 1000.0,
            emitInitial: false
        ) { [weak self] newBrightness in
            Task { @MainActor [weak self] in
                self?.handleBuiltInBrightnessChanged(newBrightness)
            }
        }

        refreshSystemDisplayStates()
        registerSystemObservers()
        let hk = SubZeroHotkeyMonitor(
            onStepDown: { [weak self] in self?.stepBrightnessDown() },
            onStepUp: { [weak self] in self?.stepBrightnessUp() }
        )
        hk.onNativeBrightnessKey = { [weak self] key, fine in
            self?.handleNativeBrightnessKey(key, fine: fine) ?? false
        }
        hk.start()
        hotkeyMonitor = hk
        refreshNativeBrightnessKeyInterception()
        updateClockTimer()
        refreshConnectionNow()
    }

    /// 扫描外接显示器、探测全套 VCP 支持与初值，并更新多屏拓扑
    public func refreshConnectionNow() {
        guard !isDisplaysAsleep else { return }
        reconnectWorkItem?.cancel()
        connectionProbeTimeout?.cancel()
        connectionRevision += 1
        let revision = connectionRevision
        isInspectingConnection = true
        topologyItems = DisplayTopologyService.snapshot()
        refreshSystemDisplayStates()

        DisplayDiagnostics.shared.record(.reconnect(reason: pendingReconnectReason))
        pendingReconnectReason = .manual
        let externalDisplays = topologyItems.filter { !$0.isBuiltIn }
        let primary = externalDisplays.first(where: { $0.id == primaryTopologyID && !$0.isMirrored })
            ?? externalDisplays.first(where: { $0.isMain && !$0.isMirrored })
            ?? externalDisplays.first(where: { !$0.isMirrored })
            ?? externalDisplays.first
        if let id = guidedCalibrationDisplayID,
           !externalDisplays.contains(where: { $0.id == id && !$0.isMirrored })
            || !topologyItems.contains(where: { $0.isBuiltIn && !$0.isMirrored }) {
            finishGuidedCalibration(measurements: nil)
        }
        let changedDisplay = primaryTopologyID != primary?.id || primaryProfileKey != primary?.brightnessProfileKey
        if changedDisplay {
            ddcController.invalidateConnection()
            visualController.clearSoftwareBrightness()
            connectedDisplay = nil
            softwareBrightnessDisplay = nil
            primaryTopologyID = primary?.id
            if pendingPrimaryBrightnessRestore != primaryTopologyID { pendingPrimaryBrightnessRestore = nil }
            activatePrimaryProfile(for: primary)
        }
        externalGroup.refresh(items: topologyItems, primaryID: primary?.id,
                              interval: Double(ddcWriteIntervalMs) / 1000,
                              builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness,
                              allowsAutomatic: allowsAutomaticDimming, forceSoftwareDimming: forceSoftwareDimming)
        if let deadline = automaticHoldUntil, deadline <= Date() { resumeAutomaticDimming() }
        flushPendingAutomaticResume()
        updateClockTimer()
        guard let primary else {
            isInspectingConnection = false
            updateExternalConnection(nil, topology: topologyItems)
            DisplayDiagnostics.shared.record(.probe(result: .unavailable))
            return
        }

        if forceSoftwareDimming {
            // Cancel queued brightness writes before applying the overlay. The probe below can still discover other VCP controls.
            ddcController.invalidateConnection()
            updateExternalConnection(connectedDisplay, topology: topologyItems, preserveCurrentBrightness: true)
        }
        let brightnessAtScanStart = unifiedExternalBrightness
        let recovery: (displayID: CGDirectDisplayID, percent: Int)? = !forceSoftwareDimming && softwareBrightnessDisplay?.id == primary.id
            ? (primary.id, max(0, brightnessAtScanStart)) : nil
        if softwareBrightnessDisplay != nil { applySoftwareBrightness() }
        connectionProbeTimeout = Task { @MainActor [weak self] in
            // IOAVService can stall in the driver without returning an error.
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.connectionRevision == revision else { return }
            DisplayDiagnostics.shared.record(.probe(result: .timedOut))
            self.updateExternalConnection(nil, topology: self.topologyItems,
                                          preserveCurrentBrightness: self.shouldPreservePrimaryBrightness(since: brightnessAtScanStart))
        }
        ddcController.reconnectAndInspect(
            targetDisplayID: primary.id,
            fallbackDisplayName: primary.name,
            restoringBrightness: recovery,
            onBrightnessWriteFailure: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleBrightnessWriteFailure(revision: revision)
                }
            }
        ) { [weak self] info in
            Task { @MainActor [weak self] in
                guard let self, self.connectionRevision == revision, !self.isDisplaysAsleep else { return }
                self.connectionProbeTimeout?.cancel()
                self.isInspectingConnection = false
                if !self.forceSoftwareDimming, info != nil, recovery == nil, self.softwareBrightnessDisplay != nil {
                    // A late result must confirm the current brightness before removing the software filter.
                    self.refreshConnectionNow()
                    return
                }
                let restored = recovery.flatMap { info?.displayID == $0.displayID ? $0.percent : nil }
                self.updateExternalConnection(
                    info, topology: self.topologyItems, restoredBrightness: restored,
                    preserveCurrentBrightness: self.shouldPreservePrimaryBrightness(since: brightnessAtScanStart)
                )
                if info != nil { self.pendingPrimaryBrightnessRestore = nil }
                let result: DisplayDiagnostics.ProbeResult = self.softwareBrightnessDisplay != nil ? .software : info != nil ? .hardware : .unavailable
                DisplayDiagnostics.shared.record(.probe(result: result))
            }
        }
    }

    private func shouldPreservePrimaryBrightness(since scanBrightness: Int) -> Bool {
        isAutomaticDimmingPaused || guidedCalibrationDisplayID != nil || hasManualPreviewAdjustment
            || (pendingPrimaryBrightnessRestore != nil && pendingPrimaryBrightnessRestore == primaryTopologyID)
            || (syncMode == .manual && primaryBrightnessProfile.lastBrightness != nil)
            || scanBrightness != unifiedExternalBrightness
    }

    func updateExternalConnection(
        _ info: ExternalDisplayInfo?,
        topology: [DisplayTopologyItem],
        restoredBrightness: Int? = nil,
        preserveCurrentBrightness: Bool = false
    ) {
        let wasControllable = canAdjustExternalBrightness
        let preserveBrightness = forceSoftwareDimming || softwareBrightnessDisplay != nil || isDraggingExternalSlider || preserveCurrentBrightness
            || (!wasControllable && hasManualPreviewAdjustment)
        let softwareWasActive = softwareBrightnessDisplay != nil
        let softwareCandidates = topology.filter { !$0.isBuiltIn && !$0.isMirrored }
        let softwareTarget: DisplayTopologyItem?
        if let primaryTopologyID {
            softwareTarget = softwareCandidates.first { $0.id == primaryTopologyID }
        } else {
            softwareTarget = softwareCandidates.first(where: { $0.id == softwareBrightnessDisplay?.id }) ?? softwareCandidates.first
        }
        topologyItems = topology
        connectedDisplay = info
        softwareBrightnessDisplay = forceSoftwareDimming || info == nil ? softwareTarget : nil
        if !forceSoftwareDimming, softwareWasActive != (softwareBrightnessDisplay != nil) {
            DisplayDiagnostics.shared.record(.softwareFallback(active: softwareBrightnessDisplay != nil))
        }

        if let info {
            if forceSoftwareDimming && softwareTarget == nil {
                statusNote = L10n.text("镜像模式下无法单独为外接屏软件调光")
            } else if softwareBrightnessDisplay != nil {
                statusNote = L10n.text("软件调光已启用，100% 为当前背光亮度")
            } else {
                statusNote = info.supportsDDCRead
                    ? nil
                    : L10n.interpolate("已连接 {0}，当前以单向 DDC 写入模式运行", info.displayName)
            }
            if !preserveBrightness, let brightness = info.initialBrightness {
                unifiedExternalBrightness = primaryBrightnessProfile.constrainedBrightness(brightness == 0 && subZeroDimming > 0 ? -subZeroDimming : brightness)
                externalBrightness = max(0, unifiedExternalBrightness)
                currentAnimatedBrightness = Double(unifiedExternalBrightness)
            }
            if let contrast = info.initialContrast { externalContrast = contrast }
            if let volume = info.initialVolume { externalVolume = volume }
            externalInputSource = info.initialInputSource
            if let gain = info.initialColorGain { externalColorGain = gain }
        } else {
            lastSyncedBrightness = nil
            if softwareBrightnessDisplay != nil {
                statusNote = L10n.text("软件调光已启用，100% 为当前背光亮度")
                if !wasControllable && !preserveBrightness && syncMode == .manual && lastScheduledBrightnessTarget == nil && subZeroDimming == 0 {
                    externalBrightness = 100
                    unifiedExternalBrightness = 100
                    cancelBrightnessRamp(at: 100)
                }
            } else {
                statusNote = L10n.text(topology.contains(where: { !$0.isBuiltIn })
                    ? "镜像模式下无法单独为外接屏软件调光"
                    : "未检测到外接显示器")
            }
        }

        applyCurrentVisualGamma(immediate: true)
        guard canAdjustExternalBrightness else { return }
        if allowsAutomaticDimming && syncMode == .synced && !isDraggingExternalSlider && !hasManualPreviewAdjustment {
            syncCurrentBrightnessToExternal(force: true)
        } else if allowsAutomaticDimming && syncMode == .clock && !isDraggingExternalSlider {
            applyClockSchedule(force: true)
        } else if !forceSoftwareDimming, let info,
                  (preserveBrightness && restoredBrightness != max(0, unifiedExternalBrightness))
                    || (info.initialBrightness.map { $0 < primaryBrightnessProfile.minimumBrightness } ?? false) {
            applyUnifiedValues(unifiedExternalBrightness, sendHardware: true, isTransitionStep: false, forceHardwareWrite: true)
        }
    }

    // MARK: - 亮度与硬件 VCP 操作

    public func setSliderEditing(_ editing: Bool) {
        isDraggingExternalSlider = editing
    }

    public func setManualExternalBrightness(_ value: Int) {
        setManualUnifiedBrightness(value.clamped(to: 0...100))
    }

    /// 综合亮度滑块调节（-85...100），硬件和软件模式共用亮度目标
    public func setManualUnifiedBrightness(_ value: Int) {
        let clamped = primaryBrightnessProfile.constrainedBrightness(value)
        updatePrimaryProfile { $0.lastBrightness = clamped }
        previewPrimaryBrightness(clamped)
        presentDualScreenOSD()
    }

    private func previewPrimaryBrightness(_ clamped: Int, sendHardware: Bool = true) {
        shouldShowOSDOnCurrentRamp = false
        cancelBrightnessRamp(at: Double(clamped))
        hasManualPreviewAdjustment = true
        manualPreviewBuiltInAnchor = effectiveBuiltInBrightness
        applyUnifiedValues(clamped, sendHardware: sendHardware, isTransitionStep: false, forceHardwareWrite: false)
    }

    /// 当外接与内置均已到达 0% 后继续触发降低亮度（F1 / ⌥F1 / ⌃⌥↓ / 界面 − 按钮）自动步入软件压暗区间
    public func stepBrightnessDown() {
        guard allowsAutomaticDimming else { return }
        if isStarted, let live = brightnessMonitor.readBuiltInBrightness() {
            builtInBrightness = live
        }

        // 若内置屏仍大于 0 且尚未由系统降到 0，则只在内置屏已到 0 时接管零下步进
        guard builtInBrightness <= 0.005 else { return }

        if unifiedExternalBrightness > 0 && virtualSubZeroBuiltIn == 0 {
            let nextExt = max(0, unifiedExternalBrightness - subZeroStepPercent)
            setManualUnifiedBrightness(nextExt)
            return
        }

        let virtualStep = Float(subZeroStepPercent) / 100.0
        let nextVirtual = max(CalibrationPoint.minBuiltIn, virtualSubZeroBuiltIn - virtualStep)
        virtualSubZeroBuiltIn = (nextVirtual <= CalibrationPoint.minBuiltIn + 0.01) ? CalibrationPoint.minBuiltIn : nextVirtual
        hasManualPreviewAdjustment = false
        manualPreviewBuiltInAnchor = nil

        if syncMode == .synced {
            var target = calibrationStore.interpolatedExternalBrightness(for: effectiveBuiltInBrightness)
            if virtualSubZeroBuiltIn < -0.02 && target > 0 {
                target = Int((virtualSubZeroBuiltIn * 100.0).rounded())
            }
            shouldShowOSDOnCurrentRamp = true
            animateUnifiedExternalBrightness(to: target, forceWrite: false)
        } else {
            applyManualBrightnessStep(unifiedExternalBrightness - subZeroStepPercent)
        }
        presentDualScreenOSD()
        statusNote = String(
            format: L10n.text("零下软件压暗：内屏 %.0f%% → 外屏 %d%%"),
            effectiveBuiltInBrightness * 100,
            unifiedExternalBrightness
        )
    }

    /// 从零下软件压暗区间逐级回升（F2 / ⌥F2 / ⌃⌥↑ / 界面 + 按钮），回到 0% 后交还硬件背光
    public func stepBrightnessUp() {
        guard allowsAutomaticDimming else { return }
        if virtualSubZeroBuiltIn < 0 {
            let virtualStep = Float(subZeroStepPercent) / 100.0
            let nextVirtual = virtualSubZeroBuiltIn + virtualStep
            virtualSubZeroBuiltIn = (nextVirtual >= -0.01) ? 0.0 : nextVirtual
            hasManualPreviewAdjustment = false
            manualPreviewBuiltInAnchor = nil

            if syncMode == .synced {
                shouldShowOSDOnCurrentRamp = true
                syncCurrentBrightnessToExternal(force: true)
            } else {
                applyManualBrightnessStep(unifiedExternalBrightness + subZeroStepPercent)
            }
            presentDualScreenOSD()
            statusNote = virtualSubZeroBuiltIn == 0
                ? L10n.text("已退出零下软件压暗")
                : String(format: L10n.text("零下软件压暗：内屏 %.0f%% → 外屏 %d%%"), effectiveBuiltInBrightness * 100, unifiedExternalBrightness)
        } else if unifiedExternalBrightness < 0 {
            let nextExt = min(0, unifiedExternalBrightness + subZeroStepPercent)
            setManualUnifiedBrightness(nextExt)
        }
    }

    private func applyManualBrightnessStep(_ requested: Int) {
        let brightness = primaryBrightnessProfile.constrainedBrightness(requested)
        updatePrimaryProfile { $0.lastBrightness = brightness }
        applyUnifiedValues(brightness, sendHardware: true, isTransitionStep: false, forceHardwareWrite: false)
    }

    /// 供单元测试模拟内置屏亮度变化
    public func simulateBuiltInBrightnessForTesting(_ value: Float) {
        handleBuiltInBrightnessChanged(min(max(value, 0.0), 1.0))
    }

    public func setManualContrast(_ value: Int) {
        let clamped = value.clamped(to: 0...100)
        externalContrast = clamped
        guard connectedDisplay != nil else { return }
        ddcController.setContrast(clamped)
    }

    public func setManualVolume(_ value: Int) {
        let clamped = value.clamped(to: 0...100)
        externalVolume = clamped
        guard connectedDisplay != nil else { return }
        ddcController.setVolume(clamped)
    }

    public func switchInputSource(_ option: InputSourceOption) {
        externalInputSource = Int(option.rawValue)
        guard connectedDisplay != nil else { return }
        ddcController.setInputSource(Int(option.rawValue)) { [weak self] ok, _ in
            Task { @MainActor [weak self] in
                self?.statusNote = ok ? L10n.interpolate("已请求切换输入源：{0}", option.displayName) : L10n.text("输入源切换指令发送失败")
            }
        }
    }

    public func setColorGain(_ gain: HardwareColorGain) {
        externalColorGain = gain
        guard connectedDisplay != nil else { return }
        ddcController.setColorGain(gain)
    }

    public func resetColorGainToDefault() {
        setColorGain(HardwareColorGain(red: 50, green: 50, blue: 50))
        statusNote = L10n.text("已发送显示器硬件 RGB 增益复位（50/50/50）")
    }

    // MARK: - 校准曲线操作

    public func resumeAutoSyncFromPreview() {
        hasManualPreviewAdjustment = false
        manualPreviewBuiltInAnchor = nil
        if syncMode == .clock {
            applyClockSchedule(force: true)
        } else {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func recordCurrentCalibrationPoint() {
        let currentBuiltIn = effectiveBuiltInBrightness
        let currentExt = unifiedExternalBrightness
        calibrationStore.addOrUpdatePoint(
            builtInBrightness: currentBuiltIn,
            externalBrightness: currentExt
        )
        persistPrimaryCurve()
        hasManualPreviewAdjustment = false
        manualPreviewBuiltInAnchor = nil
        statusNote = String(
            format: L10n.text("已记录校准点：内屏 %.0f%% → 外屏 %d%%"),
            currentBuiltIn * 100,
            currentExt
        )
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func removeCalibrationPoint(id: UUID) {
        calibrationStore.removePoint(id: id)
        persistPrimaryCurve()
        hasManualPreviewAdjustment = false
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func applyCurvePreset(_ preset: CalibrationCurvePreset) {
        calibrationStore.applyCurvePreset(preset)
        persistPrimaryCurve()
        hasManualPreviewAdjustment = false
        statusNote = L10n.interpolate("已应用映射曲线：{0}", preset.displayName)
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func setCalibrationCurveMode(_ mode: CalibrationCurveMode) {
        calibrationStore.curveMode = mode
        persistPrimaryCurve()
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func resetCalibrationToDefault() {
        calibrationStore.resetToDefault()
        persistPrimaryCurve()
        hasManualPreviewAdjustment = false
        statusNote = L10n.text("已重置为默认线性映射")
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    /// 在主设置中按具体百分比数值精准添加或更新校准锚点（支持 -85% ~ 100%）
    public func addCustomCalibrationPoint(builtInPercent: Int, externalPercent: Int) {
        let builtInFloat = Float(builtInPercent).clamped(
            to: CalibrationPoint.minBuiltIn * 100...CalibrationPoint.maxBuiltIn * 100
        ) / 100.0
        let extClamped = externalPercent.clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)
        calibrationStore.addOrUpdatePoint(builtInBrightness: builtInFloat, externalBrightness: extClamped)
        persistPrimaryCurve()
        hasManualPreviewAdjustment = false
        statusNote = L10n.interpolate("已写入校准点：内屏 {0}% → 外屏 {1}%", builtInPercent, extClamped)
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    // MARK: - 状态栏组件布局控制

    public func setMenuBarComponent(_ id: MenuBarComponentID, visible: Bool) {
        var next = menuBarConfiguration
        next.setVisible(visible, for: id)
        menuBarConfiguration = next
    }

    public func moveMenuBarComponent(_ id: MenuBarComponentID, direction: Int) {
        var next = menuBarConfiguration
        next.moveComponent(id, direction: direction)
        menuBarConfiguration = next
    }

    public func moveMenuBarComponents(fromOffsets source: IndexSet, toOffset destination: Int) {
        var next = menuBarConfiguration
        next.moveComponents(fromOffsets: source, toOffset: destination)
        menuBarConfiguration = next
    }

    public func applyMenuBarLayoutPreset(_ preset: MenuBarLayoutPreset) {
        let preservedShowIcon = menuBarConfiguration.showBrightnessInMenuBarIcon
        let preservedFooter = menuBarConfiguration.showCompactFooterStatus
        var next = MenuBarConfiguration.preset(preset)
        next.showBrightnessInMenuBarIcon = preservedShowIcon
        next.showCompactFooterStatus = preservedFooter
        menuBarConfiguration = next
        statusNote = L10n.interpolate("已切换状态栏布局：{0}", preset.displayName)
    }

    // MARK: - 配置显式保存、JSON 导出导入与重置

    public func saveAllConfiguration() {
        userDefaults.set(syncMode.rawValue, forKey: Self.syncModeKey)
        if let scheduleData = try? JSONEncoder().encode(schedule) {
            userDefaults.set(scheduleData, forKey: Self.scheduleKey)
        }
        userDefaults.set(linkContrastToBrightness, forKey: Self.linkContrastKey)
        userDefaults.set(transitionEasing.rawValue, forKey: Self.transitionEasingKey)
        userDefaults.set(transitionSpeed.rawValue, forKey: Self.transitionSpeedKey)
        userDefaults.set(subZeroDimming, forKey: Self.subZeroDimmingKey)
        userDefaults.set(isNightModeEnabled, forKey: Self.nightModeEnabledKey)
        userDefaults.set(nightModeWarmth, forKey: Self.nightModeWarmthKey)
        userDefaults.set(applyGammaToAllDisplays, forKey: Self.applyGammaAllKey)
        userDefaults.set(isDualScreenOSDEnabled, forKey: Self.dualScreenOSDKey)
        userDefaults.set(suppressSystemOSDWhenActive, forKey: Self.suppressSystemOSDKey)
        userDefaults.set(osdHideDelaySeconds, forKey: Self.osdHideDelayKey)
        userDefaults.set(pollingIntervalMs, forKey: Self.pollingIntervalKey)
        userDefaults.set(ddcWriteIntervalMs, forKey: Self.ddcWriteIntervalKey)
        userDefaults.set(subZeroStepPercent, forKey: Self.subZeroStepKey)
        if let menuData = try? JSONEncoder().encode(menuBarConfiguration) {
            userDefaults.set(menuData, forKey: Self.menuBarConfigKey)
        }
        let now = Date()
        lastSavedConfigDate = now
        userDefaults.set(now.timeIntervalSince1970, forKey: Self.lastSavedConfigDateKey)
        userDefaults.synchronize()
        statusNote = L10n.interpolate("已保存全部配置与校准数据（{0} 个锚点，{1} 个预设）", calibrationStore.points.count, presetStore.presets.count)
    }

    public func createConfigSnapshot() -> LuxLinkConfigSnapshot {
        LuxLinkConfigSnapshot(
            syncMode: syncMode,
            schedule: schedule,
            linkContrastToBrightness: linkContrastToBrightness,
            transitionEasing: transitionEasing,
            transitionSpeed: transitionSpeed,
            pollingIntervalMs: pollingIntervalMs,
            ddcWriteIntervalMs: ddcWriteIntervalMs,
            subZeroStepPercent: subZeroStepPercent,
            isDualScreenOSDEnabled: isDualScreenOSDEnabled,
            suppressSystemOSDWhenActive: suppressSystemOSDWhenActive,
            osdHideDelaySeconds: osdHideDelaySeconds,
            subZeroDimming: subZeroDimming,
            isNightModeEnabled: isNightModeEnabled,
            nightModeWarmth: nightModeWarmth,
            applyGammaToAllDisplays: applyGammaToAllDisplays,
            calibrationCurveMode: calibrationStore.curveMode,
            calibrationPoints: calibrationStore.points,
            presets: presetStore.presets,
            menuBarConfiguration: menuBarConfiguration,
            displayProfiles: displayProfiles.profiles,
            forceSoftwareDimming: forceSoftwareDimming
        )
    }

    public func exportConfigJSON() throws -> Data {
        saveAllConfiguration()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(createConfigSnapshot())
    }

    public func applyConfigSnapshot(_ snapshot: LuxLinkConfigSnapshot) {
        isLoadingProfile = true
        hasManualPreviewAdjustment = false
        manualPreviewBuiltInAnchor = nil

        pollingIntervalMs = snapshot.pollingIntervalMs
        ddcWriteIntervalMs = snapshot.ddcWriteIntervalMs
        subZeroStepPercent = snapshot.subZeroStepPercent
        isDualScreenOSDEnabled = snapshot.isDualScreenOSDEnabled
        suppressSystemOSDWhenActive = snapshot.suppressSystemOSDWhenActive
        osdHideDelaySeconds = snapshot.osdHideDelaySeconds

        linkContrastToBrightness = snapshot.linkContrastToBrightness
        transitionEasing = snapshot.transitionEasing
        transitionSpeed = snapshot.transitionSpeed
        schedule = snapshot.schedule

        calibrationStore.curveMode = snapshot.calibrationCurveMode
        calibrationStore.replacePoints(snapshot.calibrationPoints)
        var importedPrimary: DisplayBrightnessProfile?
        if let profiles = snapshot.displayProfiles {
            displayProfiles.replace(profiles)
            importedPrimary = primaryProfileKey.flatMap(displayProfiles.profile(for:))
            if let importedPrimary {
                calibrationStore.curveMode = importedPrimary.curveMode
                calibrationStore.replacePoints(importedPrimary.points)
            }
        }
        persistPrimaryCurve()
        presetStore.replacePresets(snapshot.presets)
        menuBarConfiguration = snapshot.menuBarConfiguration

        applyGammaToAllDisplays = snapshot.applyGammaToAllDisplays
        nightModeWarmth = snapshot.nightModeWarmth
        isNightModeEnabled = snapshot.isNightModeEnabled
        subZeroDimming = snapshot.subZeroDimming

        syncMode = importedPrimary?.mode ?? snapshot.syncMode
        updatePrimaryProfile { $0.mode = syncMode }
        isLoadingProfile = false
        forceSoftwareDimming = snapshot.forceSoftwareDimming
        updateClockTimer()
        if syncMode == .manual, let brightness = importedPrimary?.lastBrightness {
            cancelBrightnessRamp(at: Double(brightness))
            applyUnifiedValues(brightness, sendHardware: true, isTransitionStep: false, forceHardwareWrite: true)
        }
        if snapshot.displayProfiles != nil {
            externalGroup.restoreProfiles(builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness,
                                          allowsAutomatic: allowsAutomaticDimming)
        }
        if allowsAutomaticDimming { refreshAutomaticBrightness(resumeGroup: false) }
        saveAllConfiguration()
        statusNote = L10n.interpolate("已导入配置方案，包含 {0} 个校准点", calibrationStore.points.count)
    }

    public func importConfigJSON(_ data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let snapshot = try decoder.decode(LuxLinkConfigSnapshot.self, from: data)
        applyConfigSnapshot(snapshot)
    }

    public func resetAllSettingsToDefaults() {
        hasManualPreviewAdjustment = false
        manualPreviewBuiltInAnchor = nil
        virtualSubZeroBuiltIn = 0.0

        pollingIntervalMs = 150
        ddcWriteIntervalMs = 80
        subZeroStepPercent = 6
        isDualScreenOSDEnabled = true
        suppressSystemOSDWhenActive = true
        osdHideDelaySeconds = 1.55

        linkContrastToBrightness = false
        transitionEasing = .easeInOut
        transitionSpeed = .balanced
        schedule = .default

        calibrationStore.curveMode = .smoothSpline
        calibrationStore.resetToDefault()
        displayProfiles.replace([:])
        persistPrimaryCurve()
        presetStore.resetToBuiltIn()
        menuBarConfiguration = .preset(.simplified)

        applyGammaToAllDisplays = false
        isNightModeEnabled = false
        nightModeWarmth = 55
        subZeroDimming = 0

        syncMode = .synced
        forceSoftwareDimming = false
        externalGroup.restoreProfiles(builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness,
                                      allowsAutomatic: allowsAutomaticDimming)
        saveAllConfiguration()
        statusNote = L10n.text("已恢复出厂默认参数与状态栏简洁布局")
    }

    // MARK: - 预设管理（Presets）

    public func applyPreset(_ preset: DisplayPreset) {
        hasManualPreviewAdjustment = false
        externalContrast = preset.contrast
        externalVolume = preset.volume
        subZeroDimming = preset.subZeroDimming
        if preset.nightModeWarmth > 0 || preset.nightModeEnabled {
            nightModeWarmth = preset.nightModeWarmth
        }
        isNightModeEnabled = preset.nightModeEnabled
        syncMode = preset.syncMode

        if preset.syncMode == .manual {
            shouldShowOSDOnCurrentRamp = true
            let requested = preset.externalBrightness == 0 ? -preset.subZeroDimming : preset.externalBrightness
            let brightness = primaryBrightnessProfile.constrainedBrightness(requested)
            updatePrimaryProfile { $0.lastBrightness = brightness }
            animateUnifiedExternalBrightness(to: brightness, forceWrite: true)
            presentDualScreenOSD()
        }

        if connectedDisplay != nil {
            if connectedDisplay?.supportsContrast == true {
                ddcController.setContrast(preset.contrast)
            }
            if connectedDisplay?.supportsVolume == true {
                ddcController.setVolume(preset.volume)
            }
        }
        statusNote = L10n.interpolate("已应用预设：{0}", preset.displayName)
    }

    public func saveCurrentAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = DisplayPreset(
            name: trimmed,
            isBuiltIn: false,
            syncMode: syncMode,
            externalBrightness: externalBrightness,
            contrast: externalContrast,
            volume: externalVolume,
            subZeroDimming: subZeroDimming,
            nightModeEnabled: isNightModeEnabled,
            nightModeWarmth: nightModeWarmth
        )
        presetStore.savePreset(preset)
        statusNote = L10n.interpolate("已保存预设：{0}", trimmed)
    }

    public func deletePreset(id: UUID) {
        presetStore.deletePreset(id: id)
    }

    // MARK: - 系统原生显示联动、补光灯与安全黑屏

    public func refreshSystemDisplayStates() {
        isNightShiftSupported = systemBridge.isNightShiftSupported
        isTrueToneSupported = systemBridge.isTrueToneSupported
        if isNightShiftSupported {
            isNightShiftEnabled = systemBridge.isNightShiftEnabled()
        }
        if isTrueToneSupported {
            isTrueToneEnabled = systemBridge.isTrueToneEnabled()
        }
        if let alc = brightnessMonitor.isSystemAdaptiveBrightnessEnabled() {
            isSystemAdaptiveSupported = true
            isSystemAdaptiveEnabled = alc
        } else {
            isSystemAdaptiveSupported = false
        }
    }

    public func toggleNightShift(_ enabled: Bool) {
        if systemBridge.setNightShiftEnabled(enabled) {
            isNightShiftEnabled = enabled
        }
    }

    public func toggleTrueTone(_ enabled: Bool) {
        if systemBridge.setTrueToneEnabled(enabled) {
            isTrueToneEnabled = enabled
        }
    }

    public func toggleSystemAdaptiveBrightness(_ enabled: Bool) {
        if brightnessMonitor.setSystemAdaptiveBrightness(enabled) {
            isSystemAdaptiveEnabled = enabled
        }
    }

    /// 切换补光灯模式（视频会议快速提亮，再次点击无缝还原）
    public func toggleFacelight() {
        if isFacelightActive {
            isFacelightActive = false
            if let snap = facelightSnapshot {
                facelightSnapshot = nil
                subZeroDimming = snap.subZero
                isNightModeEnabled = snap.nightEnabled
                syncMode = snap.syncMode
                if snap.syncMode == .manual {
                    shouldShowOSDOnCurrentRamp = true
                    animateUnifiedExternalBrightness(to: snap.brightness, forceWrite: true)
                }
            }
            presentDualScreenOSD()
            statusNote = L10n.text("已关闭补光灯并恢复原亮度")
        } else {
            facelightSnapshot = (syncMode, unifiedExternalBrightness, subZeroDimming, isNightModeEnabled)
            isFacelightActive = true
            syncMode = .manual
            subZeroDimming = 0
            isNightModeEnabled = false
            shouldShowOSDOnCurrentRamp = true
            animateUnifiedExternalBrightness(to: 100, forceWrite: true)
            presentDualScreenOSD()
            statusNote = L10n.text("补光灯已开启（100% 亮白）")
        }
    }

    /// 切换安全软件黑屏或全屏清洁模式（不会触发任何硬件 VCP 0xD6 风险）
    public func setBlackOutMode(_ mode: BlackOutMode) {
        if mode == .none || mode == activeBlackOutMode {
            blackOutManager.deactivate()
            activeBlackOutMode = .none
            applyCurrentVisualGamma()
            return
        }

        let allItems = DisplayTopologyService.snapshot()
        let targets: [CGDirectDisplayID]
        let title: String

        switch mode {
        case .none:
            return
        case .externalOnly:
            targets = allItems.filter { !$0.isBuiltIn }.map(\.id)
            title = L10n.text("外接屏软件息屏")
        case .builtInOnly:
            targets = allItems.filter(\.isBuiltIn).map(\.id)
            title = L10n.text("内置屏软件息屏")
        case .cleaningAll:
            targets = allItems.map(\.id)
            title = L10n.text("屏幕清洁模式")
        }

        guard !targets.isEmpty else {
            statusNote = L10n.text("未找到可遮罩的目标屏幕")
            return
        }

        activeBlackOutMode = mode
        blackOutManager.activate(on: targets, title: title) { [weak self] in
            self?.setBlackOutMode(.none)
        }
    }

    // MARK: - 多屏拓扑与分辨率切换

    func toggleInternalOnly() {
        guard !isConfiguringInternalOnly else { return }
        if hasSuspendedDesktopDisplays {
            restoreSuspendedDesktopDisplays()
            return
        }

        let targets = DisplayTopologyService.internalOnlyTargets()
        let identities = targets.compactMap { DisplayTopologyService.RecoveryIdentity(display: $0) }
        guard !targets.isEmpty, targets.count == identities.count,
              DisplayTopologyService.resolveRecoveryIDs(identities).map({ Set($0) }) == Set(targets) else {
            statusNote = L10n.text("请打开内置屏并退出镜像后再试")
            return
        }

        isConfiguringInternalOnly = true
        suspendedDesktopDisplays = identities
        guard DisplayTopologyService.setDesktopEnabled(false, displayIDs: targets) else {
            suspendedDesktopDisplays.removeAll()
            isConfiguringInternalOnly = false
            statusNote = L10n.text("无法暂时断开外接屏")
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            guard let self else { return }
            self.topologyItems = DisplayTopologyService.snapshot()
            self.isConfiguringInternalOnly = false
            if self.topologyItems.contains(where: \.isBuiltIn)
                && self.topologyItems.allSatisfy(\.isBuiltIn) {
                self.statusNote = L10n.text("仅内置屏正在使用")
            } else {
                self.restoreSuspendedDesktopDisplays(rollingBack: true)
            }
        }
    }

    private func restoreSuspendedDesktopDisplays(rollingBack: Bool = false) {
        isConfiguringInternalOnly = true
        DisplayTopologyService.restoreInHelper(suspendedDesktopDisplays) { [weak self] accepted in
            DispatchQueue.main.async {
                guard let self else { return }
                guard accepted else {
                    self.isConfiguringInternalOnly = false
                    self.statusNote = L10n.text("无法恢复外接屏；请切回 Mac 输入源，或退出 LuxLink 后重新连接")
                    return
                }
                self.verifyRestoredDesktop(rollingBack: rollingBack, attemptsLeft: 8)
            }
        }
    }

    private func verifyRestoredDesktop(rollingBack: Bool, attemptsLeft: Int) {
        topologyItems = DisplayTopologyService.snapshot()
        if let ids = DisplayTopologyService.resolveRecoveryIDs(suspendedDesktopDisplays),
           Set(ids).isSubset(of: Set(topologyItems.map(\.id))) {
            suspendedDesktopDisplays.removeAll()
            isConfiguringInternalOnly = false
            statusNote = rollingBack ? L10n.text("无法暂时断开外接屏") : L10n.text("外接屏已恢复")
        } else if attemptsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.verifyRestoredDesktop(rollingBack: rollingBack, attemptsLeft: attemptsLeft - 1)
            }
        } else {
            isConfiguringInternalOnly = false
            statusNote = L10n.text("无法恢复外接屏；请切回 Mac 输入源，或退出 LuxLink 后重新连接")
        }
    }

    public func applyDisplayMode(_ option: DisplayModeOption, for displayID: CGDirectDisplayID) {
        if DisplayTopologyService.applyMode(option, to: displayID) {
            topologyItems = DisplayTopologyService.snapshot()
            statusNote = L10n.interpolate("已切换显示模式：{0}", option.label)
        } else {
            statusNote = L10n.text("切换显示模式失败")
        }
    }

    public func setMainDisplay(_ displayID: CGDirectDisplayID) {
        if DisplayTopologyService.setMainDisplay(displayID) {
            topologyItems = DisplayTopologyService.snapshot()
            statusNote = L10n.text("已更新主显示器")
        }
    }

    public func toggleMirroring(_ enabled: Bool) {
        guard let extID = topologyItems.first(where: { !$0.isBuiltIn })?.id,
              let builtInID = topologyItems.first(where: \.isBuiltIn)?.id else {
            return
        }
        if DisplayTopologyService.setMirroring(enabled: enabled, externalID: extID, builtInID: builtInID) {
            scheduleReconnect(delay: 1.0, reason: enabled ? L10n.text("已切换为镜像显示") : L10n.text("已切换为扩展显示"))
        }
    }

    // MARK: - 开机自启动与生命周期清理

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            isLaunchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            statusNote = enabled ? L10n.text("已开启开机自启动") : L10n.text("已关闭开机自启动")
        } catch {
            isLaunchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
            statusNote = L10n.interpolate("开机自启动设置失败：{0}", error.localizedDescription)
        }
    }

    public func cleanupBeforeTerminate() {
        finishGuidedCalibration(measurements: nil)
        automaticHoldTask?.cancel()
        connectionProbeTimeout?.cancel()
        ddcController.invalidateConnection()
        externalGroup.suspend()
        hotkeyMonitor?.stop()
        osdController.cleanup()
        blackOutManager.deactivate()
        visualController.clearSoftwareBrightness()
        visualController.restoreSystemGamma()
    }

    // MARK: - 私有同步逻辑与定时/系统监听

    func refreshNativeBrightnessKeyInterception() {
        guard #available(macOS 26, *), let hotkeyMonitor else { return }
        hasNativeBrightnessKeyAccess = isDualScreenOSDEnabled && suppressSystemOSDWhenActive && AXIsProcessTrusted()
        isNativeBrightnessKeyInterceptionActive = hotkeyMonitor.setNativeBrightnessKeyInterception(hasNativeBrightnessKeyAccess)
    }

    private func handleNativeBrightnessKey(_ key: BrightnessMediaKey, fine: Bool) -> Bool {
        guard !isDisplaysAsleep, let current = brightnessMonitor.readBuiltInBrightness() else { return false }

        if current <= 0.005 && allowsAutomaticDimming {
            if key == .down {
                stepBrightnessDown()
                return true
            }
            if virtualSubZeroBuiltIn < 0 || unifiedExternalBrightness < 0 {
                stepBrightnessUp()
                return true
            }
        }

        let target = key.nextBrightness(from: current, fine: fine)
        guard brightnessMonitor.writeBuiltInBrightness(target) else { return false }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if target == current {
                self.presentDualScreenOSD()
            } else {
                self.handleBuiltInBrightnessChanged(target)
            }
        }
        return true
    }

    private func handleBuiltInBrightnessChanged(_ newBrightness: Float) {
        let valueChanged = abs(newBrightness - builtInBrightness) > 0.002
        builtInBrightness = newBrightness
        // 一旦物理内置屏重新升亮（>0.5%），自动退出零下虚拟刻度
        if newBrightness > 0.005 && virtualSubZeroBuiltIn < 0 {
            virtualSubZeroBuiltIn = 0.0
        }

        if allowsAutomaticDimming {
            externalGroup.applyAutomatic(builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness)
        }

        if allowsAutomaticDimming, hasManualPreviewAdjustment,
           let anchor = manualPreviewBuiltInAnchor,
           abs(effectiveBuiltInBrightness - anchor) >= 0.05 {
            hasManualPreviewAdjustment = false
            manualPreviewBuiltInAnchor = nil
        }

        if valueChanged {
            presentDualScreenOSD()
        }

        guard syncMode == .synced,
              !isDisplaysAsleep,
              !isDraggingExternalSlider,
              !hasManualPreviewAdjustment else {
            return
        }
        if valueChanged {
            shouldShowOSDOnCurrentRamp = true
        }
        syncCurrentBrightnessToExternal(force: false)
    }

    private func syncCurrentBrightnessToExternal(force: Bool) {
        guard allowsAutomaticDimming, let builtIn = automaticBrightnessSource else { return }
        let target = primaryBrightnessProfile.constrainedBrightness(calibrationStore.interpolatedExternalBrightness(for: builtIn))

        if !force, let lastScheduledBrightnessTarget, lastScheduledBrightnessTarget == target {
            return
        }
        animateUnifiedExternalBrightness(to: target, forceWrite: force)
        applyLinkedContrastIfNeeded(forBrightness: max(0, target))
    }

    private func applyClockSchedule(force: Bool) {
        guard syncMode == .clock, allowsAutomaticDimming, !isDraggingExternalSlider else { return }
        let target = schedule.evaluate()
        let brightness = primaryBrightnessProfile.constrainedBrightness(target.brightness)
        if force || lastScheduledBrightnessTarget != brightness {
            animateUnifiedExternalBrightness(to: brightness, forceWrite: force)
        }
        if connectedDisplay?.supportsContrast == true && (force || externalContrast != target.contrast) {
            externalContrast = target.contrast
            ddcController.setContrast(target.contrast)
        }
    }

    /// 统一亮度平滑过渡调度器（支持硬件 0~100 与零下软件压暗 -85~-1 跨零点丝滑衔接）
    private func animateUnifiedExternalBrightness(to target: Int, forceWrite: Bool) {
        let clamped = primaryBrightnessProfile.constrainedBrightness(target)
        lastScheduledBrightnessTarget = clamped

        let delta = Double(clamped) - currentAnimatedBrightness
        let duration = transitionSpeed.duration(forDelta: delta)

        if transitionSpeed == .off || duration <= 0.01 || abs(delta) < 1.0 {
            cancelBrightnessRamp(at: Double(clamped))
            applyUnifiedValues(clamped, sendHardware: true, isTransitionStep: false, forceHardwareWrite: forceWrite)
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let wasMovingSameDirection = brightnessRamp.isActive
            && ((brightnessRamp.targetValue - currentAnimatedBrightness) * delta > 0)
        let activeEasing: TransitionEasing = wasMovingSameDirection ? .easeOut : transitionEasing

        brightnessRamp.start(
            from: currentAnimatedBrightness,
            to: Double(clamped),
            now: now,
            duration: duration,
            easing: activeEasing
        )

        if observerBag.brightnessRampTimer == nil {
            observerBag.brightnessRampTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stepBrightnessRamp()
                }
            }
        }
    }

    private func stepBrightnessRamp() {
        let now = ProcessInfo.processInfo.systemUptime
        let sample = brightnessRamp.sample(at: now)
        currentAnimatedBrightness = sample.value
        let rounded = Int(sample.value.rounded())
            .clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)

        if rounded != unifiedExternalBrightness || sample.isFinished {
            applyUnifiedValues(
                rounded,
                sendHardware: true,
                isTransitionStep: !sample.isFinished,
                forceHardwareWrite: false
            )
            if shouldShowOSDOnCurrentRamp {
                presentDualScreenOSD()
            }
        }

        if sample.isFinished {
            shouldShowOSDOnCurrentRamp = false
            cancelBrightnessRamp(at: Double(rounded))
        }
    }

    private func presentDualScreenOSD() {
        guard isDualScreenOSDEnabled else { return }
        previewDualScreenOSD()
    }

    /// 立即在所有在线屏幕顶部显示一次亮度提示条（供主设置预览与调节时触发）
    public func previewDualScreenOSD() {
        let builtInPct = Int((effectiveBuiltInBrightness * 100.0).rounded())
        osdController.show(
            builtInPercent: builtInPct,
            externalPercent: unifiedExternalBrightness,
            externalName: externalBrightnessDisplayName,
            hideDelay: osdHideDelaySeconds,
            suppressSystemOSD: suppressSystemOSDWhenActive
        )
    }

    private func applyUnifiedValues(
        _ unified: Int,
        sendHardware: Bool,
        isTransitionStep: Bool,
        forceHardwareWrite: Bool
    ) {
        let clamped = primaryBrightnessProfile.constrainedBrightness(unified)
        let wasSubZero = unifiedExternalBrightness < 0
        let targetHW = max(0, clamped)
        let targetSubZero = max(0, -clamped)
        let hwChanged = targetHW != externalBrightness

        unifiedExternalBrightness = clamped
        externalBrightness = targetHW

        if clamped < 0 || wasSubZero {
            if targetSubZero != subZeroDimming {
                isUpdatingUnifiedInternally = true
                subZeroDimming = targetSubZero
                isUpdatingUnifiedInternally = false
            }
        }

        if sendHardware && !forceSoftwareDimming && !isInspectingConnection && connectedDisplay != nil
            && (hwChanged || forceHardwareWrite || !isTransitionStep) {
            if forceHardwareWrite {
                ddcController.resetWriteCache(for: DDCProtocol.vcpBrightness)
            }
            let revision = connectionRevision
            ddcController.setBrightness(targetHW, isTransitionStep: isTransitionStep) { [weak self] ok, written in
                Task { @MainActor [weak self] in
                    guard let self, ok, self.connectionRevision == revision, self.connectedDisplay != nil else { return }
                    self.lastSyncedBrightness = written
                    self.lastSyncDate = Date()
                }
            }
        }
        if softwareBrightnessDisplay != nil { applySoftwareBrightness() }
        applyLinkedContrastIfNeeded(forBrightness: targetHW)
    }

    private func cancelBrightnessRamp(at value: Double) {
        observerBag.brightnessRampTimer?.invalidate()
        observerBag.brightnessRampTimer = nil
        brightnessRamp.cancel(at: value)
        currentAnimatedBrightness = value
    }

    private func applyLinkedContrastIfNeeded(forBrightness brightness: Int) {
        guard linkContrastToBrightness, connectedDisplay?.supportsContrast == true else { return }
        let linkedContrast = Int((55.0 + 30.0 * Double(brightness) / 100.0).rounded()).clamped(to: 55...85)
        if linkedContrast != externalContrast {
            externalContrast = linkedContrast
            ddcController.setContrast(linkedContrast)
        }
    }

    /// 以 30fps（33ms）平滑淡入淡出软件 Gamma（零下压暗与夜间护眼暖色）
    private func applyCurrentVisualGamma(immediate: Bool = false) {
        let targetSubZero = Double(subZeroDimming.clamped(to: 0...85))
        let targetWarmth = isNightModeEnabled ? Double(nightModeWarmth.clamped(to: 0...100)) : 0.0

        if immediate || transitionSpeed == .off {
            observerBag.gammaRampTimer?.invalidate()
            observerBag.gammaRampTimer = nil
            subZeroRamp.cancel(at: targetSubZero)
            warmthRamp.cancel(at: targetWarmth)
            currentAnimatedSubZero = targetSubZero
            currentAnimatedWarmth = targetWarmth
            applyVisualEffects()
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let duration = 0.32
        subZeroRamp.start(from: currentAnimatedSubZero, to: targetSubZero, now: now, duration: duration, easing: .easeInOut)
        warmthRamp.start(from: currentAnimatedWarmth, to: targetWarmth, now: now, duration: duration, easing: .easeInOut)

        if observerBag.gammaRampTimer == nil {
            observerBag.gammaRampTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stepGammaRamp()
                }
            }
        }
    }

    private func stepGammaRamp() {
        let now = ProcessInfo.processInfo.systemUptime
        let subSample = subZeroRamp.sample(at: now)
        let warmSample = warmthRamp.sample(at: now)
        currentAnimatedSubZero = subSample.value
        currentAnimatedWarmth = warmSample.value

        applyVisualEffects()

        if subSample.isFinished && warmSample.isFinished {
            observerBag.gammaRampTimer?.invalidate()
            observerBag.gammaRampTimer = nil
        }
    }

    private func applyVisualEffects() {
        let softwareID = softwareBrightnessDisplay?.id
        visualController.applyGamma(
            displayID: connectedDisplay?.displayID ?? softwareID,
            subZeroDimming: currentAnimatedSubZero,
            nightModeWarmth: currentAnimatedWarmth,
            applyToAllDisplays: applyGammaToAllDisplays,
            softwareBrightnessDisplayID: softwareID,
            independentlyDimmedDisplays: Set(externalGroup.displays.map(\.id))
        )
        applySoftwareBrightness()
    }

    private func applySoftwareBrightness() {
        visualController.applySoftwareBrightness(
            displayID: isDisplaysAsleep ? nil : softwareBrightnessDisplay?.id,
            brightness: externalBrightness,
            subZeroDimming: currentAnimatedSubZero
        )
    }

    private func updateClockTimer() {
        observerBag.clockTimer?.invalidate()
        observerBag.clockTimer = nil
        guard syncMode == .clock || !externalGroup.displays.isEmpty else { return }
        observerBag.clockTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.allowsAutomaticDimming else { return }
                self.applyClockSchedule(force: false)
                self.externalGroup.applyAutomatic(builtIn: self.automaticBrightnessSource, clock: self.schedule.evaluate().brightness)
            }
        }
    }

    private func handleTransportError(reconnectNote: String? = nil) {
        guard !isDisplaysAsleep else { return }
        let now = Date()
        if let last = lastErrorReconnectTime, now.timeIntervalSince(last) < 5.0 {
            return
        }
        lastErrorReconnectTime = now
        scheduleReconnect(delay: 1.5, reason: reconnectNote ?? L10n.text("DDC 通信中断，正在尝试重连"), event: .transportError)
    }

    private func handleBrightnessWriteFailure(revision: Int) {
        guard connectionRevision == revision, connectedDisplay != nil, !isDisplaysAsleep else { return }
        updateExternalConnection(nil, topology: DisplayTopologyService.snapshot())
        handleTransportError(reconnectNote: statusNote)
    }

    private func registerSystemObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        let wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplaysAsleep = false
                self?.scheduleReconnect(delay: 1.5, reason: L10n.text("系统休眠唤醒，正在重建外接屏连接"), event: .wake)
            }
        }
        let screensWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplaysAsleep = false
                self?.wledDisplayPower.screenChanged(isOn: true)
                self?.scheduleReconnect(delay: 1.5, reason: L10n.text("屏幕唤醒，正在重建外接屏连接"), event: .wake)
            }
        }
        let screensSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplaysAsleep = true
                self?.wledDisplayPower.screenChanged(isOn: false)
                self?.finishGuidedCalibration(measurements: nil)
                self?.ddcController.invalidateConnection()
                self?.externalGroup.suspend()
                self?.reconnectWorkItem?.cancel()
                self?.connectionProbeTimeout?.cancel()
                self?.visualController.clearSoftwareBrightness()
                self?.statusNote = L10n.text("显示器已休眠，暂停同步")
            }
        }

        let activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNativeBrightnessKeyInterception()
            }
        }
        let termObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cleanupBeforeTerminate()
            }
        }

        let cliObserver = DistributedNotificationCenter.default().addObserver(
            forName: Self.cliNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let userInfo = note.userInfo
            let action = userInfo?["action"] as? String
            let value = userInfo?["value"] as? String
            Task { @MainActor [weak self] in
                self?.handleCLIIPCCommand(action: action, value: value)
            }
        }

        observerBag.workspaceTokens = [wakeObserver, screensWakeObserver, screensSleepObserver]
        observerBag.defaultTokens = [activationObserver, termObserver]
        observerBag.distributedTokens = [cliObserver]

        CGDisplayRegisterReconfigurationCallback(
            displayReconfigCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )
    }

    private func handleCLIIPCCommand(action: String?, value: String?) {
        guard let action else { return }
        switch action {
        case "brightness":
            if let num = value.flatMap(Int.init) {
                setManualUnifiedBrightness(num)
            }
        case "step":
            if value == "down" {
                stepBrightnessDown()
            } else if value == "up" {
                stepBrightnessUp()
            }
        case "contrast":
            if let num = value.flatMap(Int.init) {
                setManualContrast(num)
            }
        case "volume":
            if let num = value.flatMap(Int.init) {
                setManualVolume(num)
            }
        case "subzero":
            if let num = value.flatMap(Int.init) {
                subZeroDimming = num
            }
        case "night":
            if let val = value {
                isNightModeEnabled = (val == "on" || val == "1" || val == "true")
            } else {
                isNightModeEnabled.toggle()
            }
        case "mode":
            if let raw = value, let mode = SyncMode(rawValue: raw) {
                syncMode = mode
            }
        case "preset":
            if let name = value,
               let preset = presetStore.presets.first(where: { $0.name == name })
                   ?? presetStore.presets.first(where: { $0.displayName == name }) {
                applyPreset(preset)
            }
        case "facelight":
            toggleFacelight()
        case "input":
            if let raw = value, let match = InputSourceOption.parseCLI(raw) {
                switchInputSource(match)
            }
        case "easing":
            if let raw = value, let easing = TransitionEasing(rawValue: raw) {
                transitionEasing = easing
            }
        case "speed":
            if let raw = value, let speed = TransitionSpeed(rawValue: raw) {
                transitionSpeed = speed
            }
        case "curvemode":
            if let raw = value {
                let mode: CalibrationCurveMode = (raw == "linear") ? .linear : .smoothSpline
                setCalibrationCurveMode(mode)
            }
        case "osd":
            if let val = value {
                isDualScreenOSDEnabled = (val == "on" || val == "1" || val == "true")
            } else {
                isDualScreenOSDEnabled.toggle()
            }
        case "save":
            saveAllConfiguration()
        case "settings":
            NotificationCenter.default.post(name: Self.openMainSettingsNotificationName, object: nil)
        default:
            break
        }
    }

    fileprivate func scheduleReconnect(delay: TimeInterval, reason: String, event: DisplayDiagnostics.ReconnectReason = .topologyChange) {
        reconnectWorkItem?.cancel()
        pendingReconnectReason = event
        statusNote = reason
        let item = DispatchWorkItem { [weak self] in
            self?.refreshConnectionNow()
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    fileprivate func handleDisplayReconfiguration() {
        let activeIDs = Set(DisplayTopologyService.activeDisplayIDs())
        if let id = primaryTopologyID, !activeIDs.contains(id) {
            ddcController.invalidateConnection()
            connectionRevision += 1
        }
        externalGroup.discardMissingDisplays(activeIDs)
        if let id = guidedCalibrationDisplayID,
           !activeIDs.contains(id) || !activeIDs.contains(where: { CGDisplayIsBuiltin($0) != 0 }) {
            finishGuidedCalibration(measurements: nil)
        }
        if softwareBrightnessDisplay != nil { applySoftwareBrightness() }
        scheduleReconnect(delay: 1.5, reason: L10n.text("显示器热插拔或拓扑变化，正在重建连接"))
    }
}

private func displayReconfigCallback(
    display: CGDirectDisplayID,
    flags: CGDisplayChangeSummaryFlags,
    userInfo: UnsafeMutableRawPointer?
) {
    guard !flags.contains(.beginConfigurationFlag), let userInfo else { return }
    let relevantFlags: CGDisplayChangeSummaryFlags = [
        .addFlag,
        .removeFlag,
        .enabledFlag,
        .disabledFlag,
        .movedFlag,
        .setModeFlag,
        .mirrorFlag,
        .unMirrorFlag
    ]
    guard !flags.intersection(relevantFlags).isEmpty else { return }

    let engine = Unmanaged<SyncEngine>.fromOpaque(userInfo).takeUnretainedValue()
    Task { @MainActor in
        engine.handleDisplayReconfiguration()
    }
}

private final class WorkspaceObserverBag: @unchecked Sendable {
    var workspaceTokens: [NSObjectProtocol] = []
    var defaultTokens: [NSObjectProtocol] = []
    var distributedTokens: [NSObjectProtocol] = []
    var clockTimer: Timer?
    var brightnessRampTimer: Timer?
    var gammaRampTimer: Timer?

    deinit {
        clockTimer?.invalidate()
        brightnessRampTimer?.invalidate()
        gammaRampTimer?.invalidate()
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens { workspaceCenter.removeObserver(token) }
        for token in defaultTokens { NotificationCenter.default.removeObserver(token) }
        let distCenter = DistributedNotificationCenter.default()
        for token in distributedTokens { distCenter.removeObserver(token) }
    }
}

extension SyncEngine {
    private func activatePrimaryProfile(for item: DisplayTopologyItem?) {
        guard let item else {
            primaryProfileKey = nil
            return
        }
        let key = item.brightnessProfileKey
        let stored = displayProfiles.profile(for: key)
        var profile = stored ?? DisplayBrightnessProfile()
        if stored == nil && displayProfiles.profiles.isEmpty {
            profile.mode = syncMode
            profile.points = calibrationStore.points
            profile.curveMode = calibrationStore.curveMode
        }
        primaryProfileKey = key
        displayProfiles.set(profile, for: key)
        isLoadingProfile = true
        calibrationStore.curveMode = profile.curveMode
        calibrationStore.replacePoints(profile.points)
        syncMode = profile.mode
        isLoadingProfile = false
        hasManualPreviewAdjustment = false
        manualPreviewBuiltInAnchor = nil
        lastScheduledBrightnessTarget = nil
        let initial = profile.constrainedBrightness(profile.lastBrightness ?? 100)
        cancelBrightnessRamp(at: Double(initial))
        unifiedExternalBrightness = initial
        externalBrightness = max(0, initial)
        subZeroDimming = max(0, -initial)
    }

    private func updatePrimaryProfile(_ change: (inout DisplayBrightnessProfile) -> Void) {
        guard let primaryProfileKey else { return }
        var profile = primaryBrightnessProfile
        change(&profile)
        displayProfiles.set(profile, for: primaryProfileKey)
    }

    private func persistPrimaryCurve() {
        updatePrimaryProfile {
            $0.points = calibrationStore.points
            $0.curveMode = calibrationStore.curveMode
        }
    }

    func configurePrimaryProfile(_ change: (inout DisplayBrightnessProfile) -> Void) {
        let previous = primaryBrightnessProfile
        updatePrimaryProfile(change)
        let profile = primaryBrightnessProfile
        if profile.mode != previous.mode { syncMode = profile.mode }
        if profile.minimumBrightness != previous.minimumBrightness {
            let target = profile.constrainedBrightness(unifiedExternalBrightness)
            if target != unifiedExternalBrightness { setManualUnifiedBrightness(target) }
            if syncMode == .synced && !hasManualPreviewAdjustment { syncCurrentBrightnessToExternal(force: true) }
            if syncMode == .clock { applyClockSchedule(force: true) }
        }
    }

    func configureSecondaryDisplay(_ display: ExternalBrightnessGroup.Display,
                                   change: (inout DisplayBrightnessProfile) -> Void) {
        externalGroup.configure(display, builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness,
                                allowsAutomatic: allowsAutomaticDimming, change: change)
    }

    func setSecondaryBrightness(_ brightness: Int, for display: ExternalBrightnessGroup.Display) {
        externalGroup.setBrightness(brightness, for: display, builtIn: effectiveBuiltInBrightness, clock: schedule.evaluate().brightness)
    }

    func setGroupBrightness(_ brightness: Int) {
        groupBrightness = brightness.clamped(to: -85...100)
        let profile = primaryBrightnessProfile
        if canAdjustExternalBrightness && profile.isInGroup {
            setManualUnifiedBrightness(profile.groupBrightness(for: groupBrightness))
        }
        externalGroup.applyGroup(groupBrightness, builtIn: effectiveBuiltInBrightness, clock: schedule.evaluate().brightness)
    }

    func pauseAutomaticDimming(minutes: Int) {
        pauseAutomaticDimming(for: TimeInterval(minutes.clamped(to: 1...1440) * 60))
    }

    func pauseAutomaticDimming(for seconds: TimeInterval) {
        automaticHoldTask?.cancel()
        let deadline = Date().addingTimeInterval(seconds)
        automaticHoldUntil = deadline
        cancelBrightnessRamp(at: Double(unifiedExternalBrightness))
        automaticHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, self.automaticHoldUntil == deadline else { return }
            self.resumeAutomaticDimming()
        }
    }

    func resumeAutomaticDimming() {
        automaticHoldTask?.cancel()
        automaticHoldTask = nil
        automaticHoldUntil = nil
        needsAutomaticResume = true
        flushPendingAutomaticResume()
    }

    private func flushPendingAutomaticResume() {
        guard needsAutomaticResume, allowsAutomaticDimming else { return }
        needsAutomaticResume = false
        refreshAutomaticBrightness(resumeGroup: true)
    }

    private func refreshAutomaticBrightness(resumeGroup: Bool) {
        if syncMode != .manual { resumeAutoSyncFromPreview() }
        externalGroup.applyAutomatic(builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness, resume: resumeGroup)
    }

    func canCalibrateDisplay(_ id: CGDirectDisplayID) -> Bool {
        guard topologyItems.contains(where: { $0.isBuiltIn && !$0.isMirrored }), !isDisplaysAsleep else { return false }
        if primaryTopologyID == id {
            return canAdjustExternalBrightness && topologyItems.contains { $0.id == id && !$0.isMirrored }
        }
        return externalGroup.displays.contains { $0.id == id && $0.channel != .scanning }
    }

    func beginGuidedCalibration(for id: CGDirectDisplayID) -> Bool {
        guard guidedCalibrationDisplayID == nil, canCalibrateDisplay(id),
              let builtIn = brightnessMonitor.readBuiltInBrightness(),
              let external = currentBrightness(for: id) else { return false }
        calibrationStart = (builtIn, virtualSubZeroBuiltIn, external, hasManualPreviewAdjustment, manualPreviewBuiltInAnchor)
        guidedCalibrationDisplayID = id
        cancelBrightnessRamp(at: Double(unifiedExternalBrightness))
        return true
    }

    func prepareCalibrationLevel(_ level: Float) -> Int? {
        guard let id = guidedCalibrationDisplayID, brightnessMonitor.writeBuiltInBrightness(level) else { return nil }
        builtInBrightness = level
        virtualSubZeroBuiltIn = 0
        let target: Int
        if id == primaryTopologyID {
            target = primaryBrightnessProfile.constrainedBrightness(calibrationStore.interpolatedExternalBrightness(for: level))
        } else if let display = externalGroup.displays.first(where: { $0.id == id }) {
            target = externalGroup.profile(for: display).syncedBrightness(for: level)
        } else {
            return nil
        }
        previewCalibrationBrightness(target)
        return target
    }

    func previewCalibrationBrightness(_ value: Int) {
        guard let id = guidedCalibrationDisplayID else { return }
        if id == primaryTopologyID {
            previewPrimaryBrightness(primaryBrightnessProfile.constrainedBrightness(value))
        } else if let display = externalGroup.displays.first(where: { $0.id == id }) {
            externalGroup.previewBrightness(value, for: display)
        }
    }

    @discardableResult
    func finishGuidedCalibration(measurements: [Int]?) -> Bool {
        guard let id = guidedCalibrationDisplayID, let original = calibrationStart else { return false }
        let anchors = measurements.flatMap(GuidedCalibration.anchors(for:))
        let canSave = anchors != nil && canCalibrateDisplay(id)
        if canSave, let anchors {
            if id == primaryTopologyID {
                calibrationStore.replacePoints(anchors)
                persistPrimaryCurve()
            } else if let display = externalGroup.displays.first(where: { $0.id == id }) {
                configureSecondaryDisplay(display) { $0.points = anchors }
            }
        }
        let activeIDs = DisplayTopologyService.activeDisplayIDs()
        if id == primaryTopologyID {
            let canWrite = !isDisplaysAsleep && activeIDs.contains(id)
            previewPrimaryBrightness(original.external, sendHardware: canWrite)
            if !canWrite { pendingPrimaryBrightnessRestore = id }
        } else if let display = externalGroup.displays.first(where: { $0.id == id }) {
            externalGroup.previewBrightness(original.external, for: display, updateDisplay: !isDisplaysAsleep && activeIDs.contains(id))
        }
        if activeIDs.contains(where: { CGDisplayIsBuiltin($0) != 0 }) {
            _ = brightnessMonitor.writeBuiltInBrightness(original.builtIn)
        }
        builtInBrightness = original.builtIn
        virtualSubZeroBuiltIn = original.virtual
        hasManualPreviewAdjustment = original.preview
        manualPreviewBuiltInAnchor = original.anchor
        calibrationStart = nil
        guidedCalibrationDisplayID = nil
        flushPendingAutomaticResume()
        if canSave && allowsAutomaticDimming {
            if id == primaryTopologyID {
                if syncMode != .manual { resumeAutoSyncFromPreview() }
            } else {
                externalGroup.applyAutomatic(builtIn: automaticBrightnessSource, clock: schedule.evaluate().brightness, resume: true)
            }
        }
        return canSave
    }

    func calibrationMinimum(for id: CGDirectDisplayID) -> Int {
        if id == primaryTopologyID { return primaryBrightnessProfile.minimumBrightness }
        guard let display = externalGroup.displays.first(where: { $0.id == id }) else { return -85 }
        return externalGroup.profile(for: display).minimumBrightness
    }

    private func currentBrightness(for id: CGDirectDisplayID) -> Int? {
        if id == primaryTopologyID { return unifiedExternalBrightness }
        return externalGroup.displays.first { $0.id == id }?.brightness
    }
}
