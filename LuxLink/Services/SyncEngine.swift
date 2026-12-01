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
    private static let lastSavedConfigDateKey = "LuxLink.lastSavedConfigDate.v1"
    nonisolated public static let cliNotificationName = Notification.Name("com.local.LuxLink.cliCommand")
    nonisolated public static let openMainSettingsNotificationName = Notification.Name("com.local.LuxLink.openMainSettings")

    public let calibrationStore: CalibrationStore
    public let presetStore: PresetStore
    private let userDefaults: UserDefaults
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
            hasManualPreviewAdjustment = false
            updateClockTimer()
            if syncMode == .synced {
                syncCurrentBrightnessToExternal(force: true)
            } else if syncMode == .clock {
                applyClockSchedule(force: true)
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
            if syncMode == .clock {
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
    /// 外接屏综合亮度（-85...100）：0...100 为硬件 DDC 背光，-85...-1 为硬件 0% 叠加软件压暗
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
    public private(set) var topologyItems: [DisplayTopologyItem] = []

    // MARK: - 软件调光、夜间护眼、系统状态与特殊模式

    public var subZeroDimming: Int {
        didSet {
            let clamped = subZeroDimming.clamped(to: 0...85)
            if subZeroDimming != clamped { subZeroDimming = clamped }
            userDefaults.set(clamped, forKey: Self.subZeroDimmingKey)
            if externalBrightness == 0 && !isUpdatingUnifiedInternally {
                unifiedExternalBrightness = -clamped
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

    private(set) var isNativeBrightnessKeyInterceptionActive = false

    func requestNativeBrightnessKeyAccess() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        AXIsProcessTrustedWithOptions(options as CFDictionary)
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
    private let observerBag = WorkspaceObserverBag()
    private var manualPreviewBuiltInAnchor: Float?
    private var lastErrorReconnectTime: Date?
    private var isDisplaysAsleep = false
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
        topologyItems = DisplayTopologyService.snapshot()
        refreshSystemDisplayStates()

        let fallbackName = NSScreen.screens
            .first(where: { screen in
                guard let id = screen.displayID else { return false }
                return CGDisplayIsBuiltin(id) == 0
            })?
            .localizedName

        ddcController.reconnectAndInspect(fallbackDisplayName: fallbackName) { [weak self] info in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.connectedDisplay = info
                if let info {
                    self.statusNote = info.supportsDDCRead
                        ? nil
                        : L10n.interpolate("已连接 {0}，当前以单向 DDC 写入模式运行", info.displayName)
                    if let b = info.initialBrightness {
                        self.externalBrightness = b
                        self.unifiedExternalBrightness = (b == 0 && self.subZeroDimming > 0) ? -self.subZeroDimming : b
                        self.currentAnimatedBrightness = Double(self.unifiedExternalBrightness)
                    }
                    if let c = info.initialContrast { self.externalContrast = c }
                    if let v = info.initialVolume { self.externalVolume = v }
                    if let input = info.initialInputSource { self.externalInputSource = input }
                    if let gain = info.initialColorGain { self.externalColorGain = gain }

                    self.applyCurrentVisualGamma(immediate: true)

                    if self.syncMode == .synced && !self.isDraggingExternalSlider && !self.hasManualPreviewAdjustment {
                        self.syncCurrentBrightnessToExternal(force: true)
                    } else if self.syncMode == .clock && !self.isDraggingExternalSlider {
                        self.applyClockSchedule(force: true)
                    }
                } else {
                    self.statusNote = L10n.text("未检测到外接显示器")
                    self.lastSyncedBrightness = nil
                }
            }
        }
    }

    // MARK: - 亮度与硬件 VCP 操作

    public func setSliderEditing(_ editing: Bool) {
        isDraggingExternalSlider = editing
    }

    public func setManualExternalBrightness(_ value: Int) {
        setManualUnifiedBrightness(value.clamped(to: 0...100))
    }

    /// 综合亮度滑块调节（-85...100）：>=0 对应硬件 DDC，-85...-1 对应硬件 0% 叠加软件压暗
    public func setManualUnifiedBrightness(_ value: Int) {
        let clamped = value.clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)
        shouldShowOSDOnCurrentRamp = false
        cancelBrightnessRamp(at: Double(clamped))
        hasManualPreviewAdjustment = true
        manualPreviewBuiltInAnchor = effectiveBuiltInBrightness
        applyUnifiedValues(clamped, sendHardware: true, isTransitionStep: false, forceHardwareWrite: false)
        presentDualScreenOSD()
    }

    /// 当外接与内置均已到达 0% 后继续触发降低亮度（F1 / ⌥F1 / ⌃⌥↓ / 界面 − 按钮）自动步入软件压暗区间
    public func stepBrightnessDown() {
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
            let nextExt = max(CalibrationPoint.minExternal, unifiedExternalBrightness - subZeroStepPercent)
            applyUnifiedValues(nextExt, sendHardware: true, isTransitionStep: false, forceHardwareWrite: false)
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
                let nextExt = min(CalibrationPoint.maxExternal, unifiedExternalBrightness + subZeroStepPercent)
                applyUnifiedValues(nextExt, sendHardware: true, isTransitionStep: false, forceHardwareWrite: false)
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
        hasManualPreviewAdjustment = false
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func applyCurvePreset(_ preset: CalibrationCurvePreset) {
        calibrationStore.applyCurvePreset(preset)
        hasManualPreviewAdjustment = false
        statusNote = L10n.interpolate("已应用映射曲线：{0}", preset.displayName)
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func setCalibrationCurveMode(_ mode: CalibrationCurveMode) {
        calibrationStore.curveMode = mode
        if syncMode == .synced {
            syncCurrentBrightnessToExternal(force: true)
        }
    }

    public func resetCalibrationToDefault() {
        calibrationStore.resetToDefault()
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
            menuBarConfiguration: menuBarConfiguration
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
        presetStore.replacePresets(snapshot.presets)
        menuBarConfiguration = snapshot.menuBarConfiguration

        applyGammaToAllDisplays = snapshot.applyGammaToAllDisplays
        nightModeWarmth = snapshot.nightModeWarmth
        isNightModeEnabled = snapshot.isNightModeEnabled
        subZeroDimming = snapshot.subZeroDimming

        syncMode = snapshot.syncMode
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
        presetStore.resetToBuiltIn()
        menuBarConfiguration = .preset(.simplified)

        applyGammaToAllDisplays = false
        isNightModeEnabled = false
        nightModeWarmth = 55
        subZeroDimming = 0

        syncMode = .synced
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
            if preset.externalBrightness == 0 && preset.subZeroDimming > 0 {
                animateUnifiedExternalBrightness(to: -preset.subZeroDimming, forceWrite: true)
            } else {
                animateUnifiedExternalBrightness(to: preset.externalBrightness, forceWrite: true)
                subZeroDimming = preset.subZeroDimming
            }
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
        hotkeyMonitor?.stop()
        osdController.cleanup()
        blackOutManager.deactivate()
        visualController.restoreSystemGamma()
    }

    // MARK: - 私有同步逻辑与定时/系统监听

    private func refreshNativeBrightnessKeyInterception() {
        guard #available(macOS 26, *), let hotkeyMonitor else { return }
        let enabled = isDualScreenOSDEnabled && suppressSystemOSDWhenActive && AXIsProcessTrusted()
        isNativeBrightnessKeyInterceptionActive = hotkeyMonitor.setNativeBrightnessKeyInterception(enabled)
    }

    private func handleNativeBrightnessKey(_ key: BrightnessMediaKey, fine: Bool) -> Bool {
        guard !isDisplaysAsleep, let current = brightnessMonitor.readBuiltInBrightness() else { return false }

        if current <= 0.005 {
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

        if hasManualPreviewAdjustment,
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
        let target = calibrationStore.interpolatedExternalBrightness(for: effectiveBuiltInBrightness)

        if !force, let lastScheduledBrightnessTarget, lastScheduledBrightnessTarget == target {
            return
        }
        animateUnifiedExternalBrightness(to: target, forceWrite: force)
        applyLinkedContrastIfNeeded(forBrightness: max(0, target))
    }

    private func applyClockSchedule(force: Bool) {
        guard syncMode == .clock, !isDisplaysAsleep, !isDraggingExternalSlider else { return }
        let target = schedule.evaluate()
        if force || lastScheduledBrightnessTarget != target.brightness {
            animateUnifiedExternalBrightness(to: target.brightness, forceWrite: force)
        }
        if connectedDisplay?.supportsContrast == true && (force || externalContrast != target.contrast) {
            externalContrast = target.contrast
            ddcController.setContrast(target.contrast)
        }
    }

    /// 统一亮度平滑过渡调度器（支持硬件 0~100 与零下软件压暗 -85~-1 跨零点丝滑衔接）
    private func animateUnifiedExternalBrightness(to target: Int, forceWrite: Bool) {
        let clamped = target.clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)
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
            externalName: connectedDisplay?.name,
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
        let clamped = unified.clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)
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

        if sendHardware && connectedDisplay != nil && (hwChanged || forceHardwareWrite || !isTransitionStep) {
            if forceHardwareWrite {
                ddcController.resetWriteCache(for: DDCProtocol.vcpBrightness)
            }
            ddcController.setBrightness(targetHW, isTransitionStep: isTransitionStep) { [weak self] ok, written in
                Task { @MainActor [weak self] in
                    guard let self, ok else { return }
                    self.lastSyncedBrightness = written
                    self.lastSyncDate = Date()
                }
            }
        }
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
            visualController.applyGamma(
                displayID: connectedDisplay?.displayID,
                subZeroDimming: targetSubZero,
                nightModeWarmth: targetWarmth,
                applyToAllDisplays: applyGammaToAllDisplays
            )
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

        visualController.applyGamma(
            displayID: connectedDisplay?.displayID,
            subZeroDimming: subSample.value,
            nightModeWarmth: warmSample.value,
            applyToAllDisplays: applyGammaToAllDisplays
        )

        if subSample.isFinished && warmSample.isFinished {
            observerBag.gammaRampTimer?.invalidate()
            observerBag.gammaRampTimer = nil
        }
    }

    private func updateClockTimer() {
        observerBag.clockTimer?.invalidate()
        observerBag.clockTimer = nil
        guard syncMode == .clock else { return }
        observerBag.clockTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyClockSchedule(force: false)
            }
        }
    }

    private func handleTransportError() {
        guard !isDisplaysAsleep else { return }
        let now = Date()
        if let last = lastErrorReconnectTime, now.timeIntervalSince(last) < 5.0 {
            return
        }
        lastErrorReconnectTime = now
        scheduleReconnect(delay: 1.5, reason: L10n.text("DDC 通信中断，正在尝试重连"))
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
                self?.scheduleReconnect(delay: 1.5, reason: L10n.text("系统休眠唤醒，正在重建外接屏连接"))
            }
        }
        let screensWakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplaysAsleep = false
                self?.scheduleReconnect(delay: 1.5, reason: L10n.text("屏幕唤醒，正在重建外接屏连接"))
            }
        }
        let screensSleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isDisplaysAsleep = true
                self?.reconnectWorkItem?.cancel()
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

    fileprivate func scheduleReconnect(delay: TimeInterval, reason: String) {
        reconnectWorkItem?.cancel()
        statusNote = reason
        let item = DispatchWorkItem { [weak self] in
            self?.refreshConnectionNow()
        }
        reconnectWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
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
        .mirrorFlag,
        .unMirrorFlag
    ]
    guard !flags.intersection(relevantFlags).isEmpty else { return }

    let engine = Unmanaged<SyncEngine>.fromOpaque(userInfo).takeUnretainedValue()
    Task { @MainActor in
        engine.scheduleReconnect(delay: 1.5, reason: L10n.text("显示器热插拔或拓扑变化，正在重建连接"))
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
