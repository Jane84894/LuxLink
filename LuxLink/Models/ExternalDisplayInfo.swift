import CoreGraphics
import Foundation

/// 外接显示器硬件 RGB 增益（VCP 0x16 / 0x18 / 0x1A）
public struct HardwareColorGain: Equatable, Sendable {
    public var red: Int
    public var green: Int
    public var blue: Int

    public init(red: Int = 50, green: Int = 50, blue: Int = 50) {
        self.red = red.clamped(to: 0...100)
        self.green = green.clamped(to: 0...100)
        self.blue = blue.clamped(to: 0...100)
    }
}

/// 已识别的外接显示器信息、当前 DDC 通信参数与初始读回值
public struct ExternalDisplayInfo: Equatable, Sendable {
    static let unnamedDisplay = "外接显示器"

    public let displayID: CGDirectDisplayID?
    public let name: String
    /// 是否经过 Apple Silicon 原生 HDMI 协议转换芯片（如 AppleDCPMCDP29XX）
    public let isHDMIConverter: Bool
    /// 探测生效的 7-bit I2C 从机地址（原生 HDMI 常用 0xB7，DP/USB-C 常用 0x37）
    public let chipAddress: UInt8
    /// 显示器报告的 VCP 0x10 最大硬件亮度值（标准显示器通常为 100）
    public let maxHardwareBrightness: Int
    /// 各 VCP 功能探测结果
    public let supportsDDCRead: Bool
    public let supportsContrast: Bool
    public let supportsVolume: Bool
    public let supportsInputSource: Bool
    public let supportsColorGain: Bool

    public let initialBrightness: Int?
    public let initialContrast: Int?
    public let initialVolume: Int?
    public let initialInputSource: Int?
    public let initialColorGain: HardwareColorGain?

    public var displayName: String {
        name == Self.unnamedDisplay ? L10n.text(Self.unnamedDisplay) : name
    }

    public init(
        displayID: CGDirectDisplayID?,
        name: String,
        isHDMIConverter: Bool,
        chipAddress: UInt8,
        maxHardwareBrightness: Int = 100,
        supportsDDCRead: Bool,
        supportsContrast: Bool = false,
        supportsVolume: Bool = false,
        supportsInputSource: Bool = false,
        supportsColorGain: Bool = false,
        initialBrightness: Int? = nil,
        initialContrast: Int? = nil,
        initialVolume: Int? = nil,
        initialInputSource: Int? = nil,
        initialColorGain: HardwareColorGain? = nil
    ) {
        self.displayID = displayID
        self.name = name
        self.isHDMIConverter = isHDMIConverter
        self.chipAddress = chipAddress
        self.maxHardwareBrightness = max(maxHardwareBrightness, 1)
        self.supportsDDCRead = supportsDDCRead
        self.supportsContrast = supportsContrast
        self.supportsVolume = supportsVolume
        self.supportsInputSource = supportsInputSource
        self.supportsColorGain = supportsColorGain
        self.initialBrightness = initialBrightness
        self.initialContrast = initialContrast
        self.initialVolume = initialVolume
        self.initialInputSource = initialInputSource
        self.initialColorGain = initialColorGain
    }
}
