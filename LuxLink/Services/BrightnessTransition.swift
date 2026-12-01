import Foundation

/// 亮度与画质过渡缓动曲线（Temporal Easing Curve）
public enum TransitionEasing: String, Codable, CaseIterable, Identifiable, Sendable {
    case easeInOut = "easeInOut"
    case easeOut = "easeOut"
    case linear = "linear"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .easeInOut: return L10n.text("缓入缓出")
        case .easeOut: return L10n.text("快起缓停")
        case .linear: return L10n.text("线性匀速")
        }
    }

    public func evaluate(_ progress: Double) -> Double {
        let t = min(max(progress, 0.0), 1.0)
        switch self {
        case .easeInOut:
            // Smoothstep S-curve：起步轻柔、中段流畅、收尾无顿挫
            return t * t * (3.0 - 2.0 * t)
        case .easeOut:
            // Cubic ease-out：对 F1/F2 响应敏捷且落地柔和缓冲
            let inv = 1.0 - t
            return 1.0 - inv * inv * inv
        case .linear:
            return t
        }
    }
}

/// 亮度过渡缓冲速度挡位
public enum TransitionSpeed: String, Codable, CaseIterable, Identifiable, Sendable {
    case off = "off"
    case fast = "fast"
    case balanced = "balanced"
    case smooth = "smooth"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return L10n.text("关闭")
        case .fast: return L10n.text("快速")
        case .balanced: return L10n.text("标准")
        case .smooth: return L10n.text("柔和")
        }
    }

    /// 根据亮度变化幅度自适应计算过渡总时长：微小波动更快收尾，大跨度变化（如切预设）从容滑移
    public func duration(forDelta delta: Double) -> TimeInterval {
        let absDelta = abs(delta)
        guard absDelta >= 0.5 else { return 0 }
        let spanRatio = min(1.0, absDelta / 40.0)
        switch self {
        case .off:
            return 0
        case .fast:
            return 0.18 + 0.16 * spanRatio
        case .balanced:
            return 0.28 + 0.34 * spanRatio
        case .smooth:
            return 0.44 + 0.52 * spanRatio
        }
    }
}

/// 纯状态机形式的可重定位缓动插值器：支持动画途中无缝切换新目标而不回弹
public struct BrightnessRampState: Sendable {
    public private(set) var startValue: Double = 0
    public private(set) var targetValue: Double = 0
    public private(set) var startTime: TimeInterval = 0
    public private(set) var duration: TimeInterval = 0
    public private(set) var easing: TransitionEasing = .easeInOut
    public private(set) var isActive: Bool = false

    public init() {}

    public mutating func start(
        from current: Double,
        to target: Double,
        now: TimeInterval,
        duration: TimeInterval,
        easing: TransitionEasing
    ) {
        self.startValue = current
        self.targetValue = target
        self.startTime = now
        self.duration = max(0, duration)
        self.easing = easing
        self.isActive = self.duration > 0.001 && abs(target - current) > 0.001
    }

    public mutating func sample(at now: TimeInterval) -> (value: Double, isFinished: Bool) {
        guard isActive else {
            return (targetValue, true)
        }
        let elapsed = max(0, now - startTime)
        if elapsed >= duration {
            isActive = false
            return (targetValue, true)
        }
        let progress = elapsed / duration
        let eased = easing.evaluate(progress)
        let current = startValue + (targetValue - startValue) * eased
        return (current, false)
    }

    public mutating func cancel(at value: Double) {
        startValue = value
        targetValue = value
        duration = 0
        isActive = false
    }
}
