import Foundation
import Observation

/// 校准映射曲线插值模式
public enum CalibrationCurveMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case smoothSpline = "smoothSpline"
    case linear = "linear"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smoothSpline: return L10n.text("平滑样条")
        case .linear: return L10n.text("分段折线")
        }
    }
}

/// 内置典型显示器亮度响应曲线预设
public enum CalibrationCurvePreset: String, CaseIterable, Identifiable, Sendable {
    case linearStandard
    case softShadows
    case brightBoost
    case nightSubZero

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .linearStandard: return L10n.text("线性标准")
        case .softShadows: return L10n.text("柔和暗部")
        case .brightBoost: return L10n.text("暗部提亮")
        case .nightSubZero: return L10n.text("零下夜用")
        }
    }

    public var points: [CalibrationPoint] {
        switch self {
        case .linearStandard:
            return [
                CalibrationPoint(builtInBrightness: 0.0, externalBrightness: 0),
                CalibrationPoint(builtInBrightness: 1.0, externalBrightness: 100)
            ]
        case .softShadows:
            return [
                CalibrationPoint(builtInBrightness: 0.0, externalBrightness: 5),
                CalibrationPoint(builtInBrightness: 0.25, externalBrightness: 14),
                CalibrationPoint(builtInBrightness: 0.50, externalBrightness: 32),
                CalibrationPoint(builtInBrightness: 0.75, externalBrightness: 62),
                CalibrationPoint(builtInBrightness: 1.0, externalBrightness: 100)
            ]
        case .brightBoost:
            return [
                CalibrationPoint(builtInBrightness: 0.0, externalBrightness: 8),
                CalibrationPoint(builtInBrightness: 0.25, externalBrightness: 42),
                CalibrationPoint(builtInBrightness: 0.50, externalBrightness: 68),
                CalibrationPoint(builtInBrightness: 0.75, externalBrightness: 87),
                CalibrationPoint(builtInBrightness: 1.0, externalBrightness: 100)
            ]
        case .nightSubZero:
            // 包含软件压暗负区间：低亮段平滑跨越 0% 自动进入软件压暗
            return [
                CalibrationPoint(builtInBrightness: -0.85, externalBrightness: -85),
                CalibrationPoint(builtInBrightness: 0.0, externalBrightness: -28),
                CalibrationPoint(builtInBrightness: 0.20, externalBrightness: 8),
                CalibrationPoint(builtInBrightness: 0.60, externalBrightness: 48),
                CalibrationPoint(builtInBrightness: 1.0, externalBrightness: 100)
            ]
        }
    }
}

/// 采样点数据结构（用于图表绘制连续平滑曲线）
public struct CurveSamplePoint: Identifiable, Equatable, Sendable {
    public let id: Int
    public let x: Double
    public let y: Double
}

/// 负责管理双屏亮度校准曲线（支持 -85%...+100% 硬件与软件压暗全区间）、单调三次样条/分段线性插值及持久化
@Observable
public final class CalibrationStore {
    public static let defaultStorageKey = "LuxLink.calibrationPoints.v1"
    /// 判定“接近已有锚点”的内置屏亮度容差，防止在相近亮度下堆积冲突点
    public static let mergeThreshold: Float = 0.02

    public private(set) var points: [CalibrationPoint]
    public var curveMode: CalibrationCurveMode {
        didSet {
            userDefaults.set(curveMode.rawValue, forKey: modeStorageKey)
        }
    }

    private let userDefaults: UserDefaults
    private let storageKey: String
    private let modeStorageKey: String

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = CalibrationStore.defaultStorageKey
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.modeStorageKey = "\(storageKey).mode"
        self.points = Self.loadPoints(from: userDefaults, key: storageKey)
        if let rawMode = userDefaults.string(forKey: "\(storageKey).mode"),
           let mode = CalibrationCurveMode(rawValue: rawMode) {
            self.curveMode = mode
        } else {
            self.curveMode = .smoothSpline
        }
    }

    public static var defaultPoints: [CalibrationPoint] {
        CalibrationCurvePreset.linearStandard.points
    }

    /// 计算指定内置屏有效亮度（-0.85~1.0）对应的外接屏综合亮度浮点目标（-85.0~100.0）
    public func interpolatedExactExternalBrightness(for builtIn: Float) -> Double {
        Self.interpolatedBrightness(at: builtIn, points: points, mode: curveMode)
    }

    static func interpolatedBrightness(at builtIn: Float, points: [CalibrationPoint], mode: CalibrationCurveMode) -> Double {
        let x = Double(min(max(builtIn, CalibrationPoint.minBuiltIn), CalibrationPoint.maxBuiltIn))
        guard let first = points.first, let last = points.last else {
            return x * 100.0
        }

        // 若低于用户当前最低校准锚点（例如尚未标定负区间时按下 0% 之后的 F1），
        // 直接从最低锚点线性平滑延伸至 (-0.85, -85)，保证第一下按键就能立即进入明显感知的软件压暗
        if x < Double(first.builtInBrightness) {
            let floorX = Double(CalibrationPoint.minBuiltIn)
            let floorY = Double(min(CalibrationPoint.minExternal, first.externalBrightness))
            let firstX = Double(first.builtInBrightness)
            let firstY = Double(first.externalBrightness)
            let dx = firstX - floorX
            guard dx > 0.0001 else { return floorY }
            let ratio = max(0.0, (x - floorX) / dx)
            return (floorY + ratio * (firstY - floorY))
                .clamped(to: Double(CalibrationPoint.minExternal)...Double(CalibrationPoint.maxExternal))
        }

        if x >= Double(last.builtInBrightness) {
            return Double(last.externalBrightness)
        }

        if mode == .smoothSpline && points.count >= 3 {
            return monotoneCubicInterpolate(points: points, x: x)
                .clamped(to: Double(CalibrationPoint.minExternal)...Double(CalibrationPoint.maxExternal))
        }
        return piecewiseLinearInterpolate(points: points, x: x)
            .clamped(to: Double(CalibrationPoint.minExternal)...Double(CalibrationPoint.maxExternal))
    }

    /// 计算指定内置屏有效亮度对应的外接屏综合目标亮度（截断至 -85...100 整数）
    public func interpolatedExternalBrightness(for builtIn: Float) -> Int {
        Int(interpolatedExactExternalBrightness(for: builtIn).rounded())
            .clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)
    }

    /// 生成用于 Swift Charts 绘制平滑曲线的高密度采样点（默认 0...100%，可传入 -0.85 展示全区间）
    public func sampledCurvePoints(steps: Int = 50, from lowerBound: Float = 0.0) -> [CurveSamplePoint] {
        let count = max(2, steps)
        let start = min(max(lowerBound, CalibrationPoint.minBuiltIn), 0.0)
        let span = 1.0 - start
        return (0...count).map { idx in
            let ratio = start + (Float(idx) / Float(count)) * span
            let y = interpolatedExactExternalBrightness(for: ratio)
            return CurveSamplePoint(id: idx, x: Double(ratio) * 100.0, y: y)
        }
    }

    /// 添加或更新当前亮度校准点（支持正负全区间）；若与已有锚点差值小于 mergeThreshold 则原地更新
    public func addOrUpdatePoint(builtInBrightness: Float, externalBrightness: Int) {
        let clampedBuiltIn = min(max(builtInBrightness, CalibrationPoint.minBuiltIn), CalibrationPoint.maxBuiltIn)
        let clampedExternal = externalBrightness.clamped(to: CalibrationPoint.minExternal...CalibrationPoint.maxExternal)

        if let nearestIndex = points.indices.min(by: {
            abs(points[$0].builtInBrightness - clampedBuiltIn) < abs(points[$1].builtInBrightness - clampedBuiltIn)
        }), abs(points[nearestIndex].builtInBrightness - clampedBuiltIn) < Self.mergeThreshold {
            let existing = points[nearestIndex]
            let updatedBuiltIn = existing.isEndpoint ? existing.builtInBrightness : clampedBuiltIn
            points[nearestIndex] = CalibrationPoint(
                id: existing.id,
                builtInBrightness: updatedBuiltIn,
                externalBrightness: clampedExternal
            )
        } else {
            points.append(CalibrationPoint(
                builtInBrightness: clampedBuiltIn,
                externalBrightness: clampedExternal
            ))
        }

        points = Self.normalized(points)
        save()
    }

    /// 删除指定非基准端点校准点（负区间的自定义校准点也可删除）
    public func removePoint(id: UUID) {
        guard let index = points.firstIndex(where: { $0.id == id }),
              !points[index].isEndpoint else {
            return
        }
        points.remove(at: index)
        points = Self.normalized(points)
        save()
    }

    /// 应用内置曲线模板
    public func applyCurvePreset(_ preset: CalibrationCurvePreset) {
        points = Self.normalized(preset.points)
        save()
    }

    /// 重置为默认线性映射 [0.0 -> 0, 1.0 -> 100]
    public func resetToDefault() {
        applyCurvePreset(.linearStandard)
    }

    /// 用完整校准点集合替换当前曲线并持久化（供导入配置使用）
    public func replacePoints(_ newPoints: [CalibrationPoint]) {
        points = Self.normalized(newPoints.isEmpty ? Self.defaultPoints : newPoints)
        save()
    }

    // MARK: - 插值算法与负区间延伸

    private static func piecewiseLinearInterpolate(points evalPoints: [CalibrationPoint], x: Double) -> Double {
        for idx in 0..<(evalPoints.count - 1) {
            let x0 = Double(evalPoints[idx].builtInBrightness)
            let x1 = Double(evalPoints[idx + 1].builtInBrightness)
            let y0 = Double(evalPoints[idx].externalBrightness)
            let y1 = Double(evalPoints[idx + 1].externalBrightness)
            if x >= x0 && x <= x1 {
                let dx = x1 - x0
                guard dx > 0.0001 else { return y1 }
                return y0 + ((x - x0) / dx) * (y1 - y0)
            }
        }
        return Double(evalPoints.last?.externalBrightness ?? 100)
    }

    /// Fritsch-Carlson 单调三次埃尔米特样条（Monotone Cubic Hermite Spline）
    private static func monotoneCubicInterpolate(points evalPoints: [CalibrationPoint], x: Double) -> Double {
        let n = evalPoints.count
        let xs = evalPoints.map { Double($0.builtInBrightness) }
        let ys = evalPoints.map { Double($0.externalBrightness) }

        var h = [Double](repeating: 0, count: n - 1)
        var delta = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = max(0.0001, xs[i + 1] - xs[i])
            delta[i] = (ys[i + 1] - ys[i]) / h[i]
        }

        var tangents = [Double](repeating: 0, count: n)
        tangents[0] = delta[0]
        tangents[n - 1] = delta[n - 2]

        for i in 1..<(n - 1) {
            if delta[i - 1] * delta[i] <= 0 {
                tangents[i] = 0
            } else {
                let w1 = 2.0 * h[i] + h[i - 1]
                let w2 = h[i] + 2.0 * h[i - 1]
                tangents[i] = (w1 + w2) / (w1 / delta[i - 1] + w2 / delta[i])
            }
        }

        for i in 0..<(n - 1) {
            if abs(delta[i]) < 1e-6 {
                tangents[i] = 0
                tangents[i + 1] = 0
            } else {
                let alpha = tangents[i] / delta[i]
                let beta = tangents[i + 1] / delta[i]
                let sq = alpha * alpha + beta * beta
                if sq > 9.0 {
                    let tau = 3.0 / sqrt(sq)
                    tangents[i] = tau * alpha * delta[i]
                    tangents[i + 1] = tau * beta * delta[i]
                }
            }
        }

        for i in 0..<(n - 1) {
            if x >= xs[i] && x <= xs[i + 1] {
                let t = (x - xs[i]) / h[i]
                let t2 = t * t
                let t3 = t2 * t
                let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
                let h10 = t3 - 2.0 * t2 + t
                let h01 = -2.0 * t3 + 3.0 * t2
                let h11 = t3 - t2
                return h00 * ys[i] + h10 * h[i] * tangents[i] + h01 * ys[i + 1] + h11 * h[i] * tangents[i + 1]
            }
        }
        return ys.last ?? 100.0
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(points) else { return }
        userDefaults.set(data, forKey: storageKey)
    }

    private static func loadPoints(from defaults: UserDefaults, key: String) -> [CalibrationPoint] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([CalibrationPoint].self, from: data),
              !decoded.isEmpty else {
            return defaultPoints
        }
        return normalized(decoded)
    }

    /// 按内置亮度升序排列并确保 0.0 / 1.0 端点始终存在
    static func normalized(_ raw: [CalibrationPoint]) -> [CalibrationPoint] {
        var valid = raw.filter { $0.builtInBrightness.isFinite }.map {
            CalibrationPoint(id: $0.id, builtInBrightness: $0.builtInBrightness, externalBrightness: $0.externalBrightness)
        }
        if !valid.contains(where: { abs($0.builtInBrightness) < 0.0001 }) {
            valid.append(CalibrationPoint(builtInBrightness: 0.0, externalBrightness: 0))
        }
        if !valid.contains(where: { abs($0.builtInBrightness - 1.0) < 0.0001 }) {
            valid.append(CalibrationPoint(builtInBrightness: 1.0, externalBrightness: 100))
        }
        var seen = Set<Float>()
        return valid.sorted { $0.builtInBrightness < $1.builtInBrightness }
            .filter { seen.insert($0.builtInBrightness).inserted }
    }
}

public extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
