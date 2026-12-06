import Foundation

/// VESA MCCS 常用输入源编码（VCP 0x60）
public enum InputSourceOption: UInt16, Codable, CaseIterable, Identifiable, Sendable {
    case displayPort1 = 0x0F
    case displayPort2 = 0x10
    case hdmi1 = 0x11
    case hdmi2 = 0x12
    case usbC = 0x1B

    public var id: UInt16 { rawValue }

    public var displayName: String {
        switch self {
        case .displayPort1: return "DisplayPort 1"
        case .displayPort2: return "DisplayPort 2"
        case .hdmi1: return "HDMI 1"
        case .hdmi2: return "HDMI 2"
        case .usbC: return "USB-C"
        }
    }

    public static func label(for code: Int?) -> String {
        guard let code else { return L10n.text("未知") }
        if let known = InputSourceOption(rawValue: UInt16(clamping: code)) {
            return known.displayName
        }
        return String(format: L10n.text("输入 0x%02X"), code)
    }

    public static func parseCLI(_ raw: String) -> InputSourceOption? {
        let normalized = raw.lowercased().replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "dp1", "displayport1": return .displayPort1
        case "dp2", "displayport2": return .displayPort2
        case "hdmi1": return .hdmi1
        case "hdmi2": return .hdmi2
        case "usbc", "usb-c", "typec": return .usbC
        default: return nil
        }
    }
}

/// A visibility preference, independent of the monitor's active input and DDC support.
struct InputSourceVisibility: Equatable {
    private(set) var hidden: Set<InputSourceOption>

    init(hiddenCodes: [Int] = []) {
        hidden = Set(hiddenCodes.compactMap { code in
            UInt16(exactly: code).flatMap(InputSourceOption.init(rawValue:))
        })
    }

    var hiddenCodes: [Int] { hidden.map { Int($0.rawValue) }.sorted() }
    var visibleOptions: [InputSourceOption] {
        InputSourceOption.allCases.filter(isVisible)
    }

    func isVisible(_ option: InputSourceOption) -> Bool { !hidden.contains(option) }

    mutating func setVisible(_ visible: Bool, for option: InputSourceOption) {
        if visible { hidden.remove(option) } else { hidden.insert(option) }
    }
}

/// 一键场景预设模型（对标 Lunar Presets）
public struct DisplayPreset: Codable, Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var isBuiltIn: Bool
    public var syncMode: SyncMode
    public var externalBrightness: Int
    public var contrast: Int
    public var volume: Int
    public var subZeroDimming: Int
    public var nightModeEnabled: Bool
    public var nightModeWarmth: Int

    public var displayName: String {
        isBuiltIn ? L10n.text(name) : name
    }

    public init(
        id: UUID = UUID(),
        name: String,
        isBuiltIn: Bool = false,
        syncMode: SyncMode,
        externalBrightness: Int,
        contrast: Int,
        volume: Int,
        subZeroDimming: Int,
        nightModeEnabled: Bool,
        nightModeWarmth: Int
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.syncMode = syncMode
        self.externalBrightness = externalBrightness.clamped(to: 0...100)
        self.contrast = contrast.clamped(to: 0...100)
        self.volume = volume.clamped(to: 0...100)
        self.subZeroDimming = subZeroDimming.clamped(to: 0...85)
        self.nightModeEnabled = nightModeEnabled
        self.nightModeWarmth = nightModeWarmth.clamped(to: 0...100)
    }
}
