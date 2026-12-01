import Foundation

/// 自适应亮度调节模式（对标 Lunar Synced / Clock / Manual）
public enum SyncMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case synced = "synced"
    case clock = "clock"
    case manual = "manual"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .synced: return L10n.text("双屏联动")
        case .clock: return L10n.text("昼夜定时")
        case .manual: return L10n.text("纯手动")
        }
    }

    public var shortHint: String {
        switch self {
        case .synced: return L10n.text("实时跟踪 MacBook 内置屏与 F1/F2 按键")
        case .clock: return L10n.text("按日出/日落时间曲线平滑调光（合盖可用）")
        case .manual: return L10n.text("保持当前硬件与软件设置，不自动覆盖")
        }
    }
}

/// 昼夜定时调光曲线配置与插值器
public struct BrightnessSchedule: Codable, Equatable, Sendable {
    /// 白天开始时间（分钟，0~1439，默认 08:00）
    public var dayStartMinute: Int
    /// 夜间开始时间（分钟，0~1439，默认 20:00）
    public var nightStartMinute: Int
    /// 过渡时长（分钟，默认 60 分钟）
    public var transitionMinutes: Int
    public var dayBrightness: Int
    public var nightBrightness: Int
    public var dayContrast: Int
    public var nightContrast: Int

    public init(
        dayStartMinute: Int = 8 * 60,
        nightStartMinute: Int = 20 * 60,
        transitionMinutes: Int = 60,
        dayBrightness: Int = 85,
        nightBrightness: Int = 25,
        dayContrast: Int = 85,
        nightContrast: Int = 68
    ) {
        self.dayStartMinute = dayStartMinute.clamped(to: 0...1439)
        self.nightStartMinute = nightStartMinute.clamped(to: 0...1439)
        self.transitionMinutes = max(1, transitionMinutes)
        self.dayBrightness = dayBrightness.clamped(to: 0...100)
        self.nightBrightness = nightBrightness.clamped(to: 0...100)
        self.dayContrast = dayContrast.clamped(to: 0...100)
        self.nightContrast = nightContrast.clamped(to: 0...100)
    }

    public static var `default`: BrightnessSchedule { BrightnessSchedule() }

    /// 计算指定时刻（当天第 minuteOfDay 分钟）对应的目标亮度与对比度
    public func evaluate(minuteOfDay: Int) -> (brightness: Int, contrast: Int) {
        let m = ((minuteOfDay % 1440) + 1440) % 1440
        let dawnStart = ((dayStartMinute - transitionMinutes) % 1440 + 1440) % 1440
        let duskEnd = (nightStartMinute + transitionMinutes) % 1440

        let dayFactor: Double
        if isWithin(minute: m, start: dayStartMinute, end: nightStartMinute) {
            dayFactor = 1.0
        } else if isWithin(minute: m, start: nightStartMinute, end: duskEnd) {
            let elapsed = forwardDistance(from: nightStartMinute, to: m)
            dayFactor = 1.0 - min(1.0, Double(elapsed) / Double(transitionMinutes))
        } else if isWithin(minute: m, start: dawnStart, end: dayStartMinute) {
            let elapsed = forwardDistance(from: dawnStart, to: m)
            dayFactor = min(1.0, Double(elapsed) / Double(transitionMinutes))
        } else {
            dayFactor = 0.0
        }

        let b = Double(nightBrightness) + dayFactor * Double(dayBrightness - nightBrightness)
        let c = Double(nightContrast) + dayFactor * Double(dayContrast - nightContrast)
        return (Int(b.rounded()).clamped(to: 0...100), Int(c.rounded()).clamped(to: 0...100))
    }

    public func evaluate(date: Date = Date(), calendar: Calendar = .current) -> (brightness: Int, contrast: Int) {
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let minuteOfDay = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        return evaluate(minuteOfDay: minuteOfDay)
    }

    private func isWithin(minute: Int, start: Int, end: Int) -> Bool {
        if start <= end {
            return minute >= start && minute < end
        }
        return minute >= start || minute < end
    }

    private func forwardDistance(from start: Int, to target: Int) -> Int {
        ((target - start) % 1440 + 1440) % 1440
    }
}
