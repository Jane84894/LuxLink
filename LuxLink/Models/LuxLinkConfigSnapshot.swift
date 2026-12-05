import Foundation

/// 完整应用配置快照（支持一键本地保存、JSON 配置文件导出与导入恢复）
public struct LuxLinkConfigSnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var exportedAt: Date

    // 同步与曲线行为
    public var syncMode: SyncMode
    public var schedule: BrightnessSchedule
    public var linkContrastToBrightness: Bool
    public var transitionEasing: TransitionEasing
    public var transitionSpeed: TransitionSpeed

    // 详细底层与交互参数
    public var pollingIntervalMs: Int
    public var ddcWriteIntervalMs: Int
    public var subZeroStepPercent: Int
    public var isDualScreenOSDEnabled: Bool
    public var suppressSystemOSDWhenActive: Bool
    public var osdHideDelaySeconds: Double

    // 软件压暗与护眼
    public var subZeroDimming: Int
    public var isNightModeEnabled: Bool
    public var nightModeWarmth: Int
    public var applyGammaToAllDisplays: Bool
    public var forceSoftwareDimming: Bool

    // 校准曲线与场景预设
    public var calibrationCurveMode: CalibrationCurveMode
    public var calibrationPoints: [CalibrationPoint]
    public var presets: [DisplayPreset]

    // 状态栏组件布局
    public var menuBarConfiguration: MenuBarConfiguration
    public var displayProfiles: [String: DisplayBrightnessProfile]?

    public init(
        version: Int = 1,
        exportedAt: Date = Date(),
        syncMode: SyncMode,
        schedule: BrightnessSchedule,
        linkContrastToBrightness: Bool,
        transitionEasing: TransitionEasing,
        transitionSpeed: TransitionSpeed,
        pollingIntervalMs: Int,
        ddcWriteIntervalMs: Int,
        subZeroStepPercent: Int,
        isDualScreenOSDEnabled: Bool,
        suppressSystemOSDWhenActive: Bool = true,
        osdHideDelaySeconds: Double,
        subZeroDimming: Int,
        isNightModeEnabled: Bool,
        nightModeWarmth: Int,
        applyGammaToAllDisplays: Bool,
        calibrationCurveMode: CalibrationCurveMode,
        calibrationPoints: [CalibrationPoint],
        presets: [DisplayPreset],
        menuBarConfiguration: MenuBarConfiguration,
        displayProfiles: [String: DisplayBrightnessProfile]? = nil,
        forceSoftwareDimming: Bool = false
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.syncMode = syncMode
        self.schedule = schedule
        self.linkContrastToBrightness = linkContrastToBrightness
        self.transitionEasing = transitionEasing
        self.transitionSpeed = transitionSpeed
        self.pollingIntervalMs = pollingIntervalMs
        self.ddcWriteIntervalMs = ddcWriteIntervalMs
        self.subZeroStepPercent = subZeroStepPercent
        self.isDualScreenOSDEnabled = isDualScreenOSDEnabled
        self.suppressSystemOSDWhenActive = suppressSystemOSDWhenActive
        self.osdHideDelaySeconds = osdHideDelaySeconds
        self.subZeroDimming = subZeroDimming
        self.isNightModeEnabled = isNightModeEnabled
        self.nightModeWarmth = nightModeWarmth
        self.applyGammaToAllDisplays = applyGammaToAllDisplays
        self.forceSoftwareDimming = forceSoftwareDimming
        self.calibrationCurveMode = calibrationCurveMode
        self.calibrationPoints = calibrationPoints
        self.presets = presets
        self.menuBarConfiguration = menuBarConfiguration
        self.displayProfiles = displayProfiles
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        self.exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date()
        self.syncMode = try container.decode(SyncMode.self, forKey: .syncMode)
        self.schedule = try container.decode(BrightnessSchedule.self, forKey: .schedule)
        self.linkContrastToBrightness = try container.decode(Bool.self, forKey: .linkContrastToBrightness)
        self.transitionEasing = try container.decode(TransitionEasing.self, forKey: .transitionEasing)
        self.transitionSpeed = try container.decode(TransitionSpeed.self, forKey: .transitionSpeed)
        self.pollingIntervalMs = try container.decodeIfPresent(Int.self, forKey: .pollingIntervalMs) ?? 150
        self.ddcWriteIntervalMs = try container.decodeIfPresent(Int.self, forKey: .ddcWriteIntervalMs) ?? 80
        self.subZeroStepPercent = try container.decodeIfPresent(Int.self, forKey: .subZeroStepPercent) ?? 6
        self.isDualScreenOSDEnabled = try container.decodeIfPresent(Bool.self, forKey: .isDualScreenOSDEnabled) ?? true
        self.suppressSystemOSDWhenActive = try container.decodeIfPresent(Bool.self, forKey: .suppressSystemOSDWhenActive) ?? true
        self.osdHideDelaySeconds = try container.decodeIfPresent(Double.self, forKey: .osdHideDelaySeconds) ?? 1.55
        self.subZeroDimming = try container.decode(Int.self, forKey: .subZeroDimming)
        self.isNightModeEnabled = try container.decode(Bool.self, forKey: .isNightModeEnabled)
        self.nightModeWarmth = try container.decode(Int.self, forKey: .nightModeWarmth)
        self.applyGammaToAllDisplays = try container.decode(Bool.self, forKey: .applyGammaToAllDisplays)
        self.forceSoftwareDimming = try container.decodeIfPresent(Bool.self, forKey: .forceSoftwareDimming) ?? false
        self.calibrationCurveMode = try container.decode(CalibrationCurveMode.self, forKey: .calibrationCurveMode)
        self.calibrationPoints = try container.decode([CalibrationPoint].self, forKey: .calibrationPoints)
        self.presets = try container.decode([DisplayPreset].self, forKey: .presets)
        self.menuBarConfiguration = try container.decode(MenuBarConfiguration.self, forKey: .menuBarConfiguration)
        self.displayProfiles = try container.decodeIfPresent([String: DisplayBrightnessProfile].self, forKey: .displayProfiles)
    }
}
