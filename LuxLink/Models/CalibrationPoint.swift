import Foundation

/// 单条双屏亮度校准锚点：
/// - builtInBrightness: 内置屏有效亮度（0.0~1.0 为硬件背光，-0.85~0.0 为 0% 后继续降亮的软件压暗区间）
/// - externalBrightness: 外接屏综合亮度（0~100 为 DDC 硬件背光，-85~-1 为硬件 0% 基础上叠加的软件压暗百分比）
public struct CalibrationPoint: Codable, Identifiable, Equatable, Hashable, Sendable {
    public static let minBuiltIn: Float = -0.85
    public static let maxBuiltIn: Float = 1.0
    public static let minExternal: Int = -85
    public static let maxExternal: Int = 100

    public let id: UUID
    public var builtInBrightness: Float
    public var externalBrightness: Int

    public init(id: UUID = UUID(), builtInBrightness: Float, externalBrightness: Int) {
        self.id = id
        self.builtInBrightness = min(max(builtInBrightness, Self.minBuiltIn), Self.maxBuiltIn)
        self.externalBrightness = min(max(externalBrightness, Self.minExternal), Self.maxExternal)
    }

    /// 是否为固定基准端点（0.0 或 1.0），端点允许修改映射值但不可删除
    public var isEndpoint: Bool {
        abs(builtInBrightness - 0.0) < 0.0001 || abs(builtInBrightness - 1.0) < 0.0001
    }
}
