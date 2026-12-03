import AppKit
import CoreGraphics
import Foundation

/// 单个可选显示模式（分辨率、HiDPI 与刷新率）
public struct DisplayModeOption: Identifiable, Hashable, Sendable {
    public let id: String
    public let width: Int
    public let height: Int
    public let refreshRate: Int
    public let isHiDPI: Bool
    public let ioDisplayModeID: Int32

    public var label: String {
        let hidpiTag = isHiDPI ? " HiDPI" : ""
        let hzTag = refreshRate > 0 ? " @ \(refreshRate)Hz" : ""
        return "\(width)×\(height)\(hidpiTag)\(hzTag)"
    }
}

/// 屏幕拓扑信息与当前模式摘要
public struct DisplayTopologyItem: Identifiable, Equatable, Sendable {
    public let id: CGDirectDisplayID
    public let name: String
    public let isBuiltIn: Bool
    public let isMain: Bool
    public let isMirrored: Bool
    public let currentModeID: String?
    public let availableModes: [DisplayModeOption]
}

/// 基于公开 CoreGraphics API 的多屏拓扑与分辨率/刷新率管理服务
public enum DisplayTopologyService {
    /// 扫描当前活跃显示器列表及可用桌面显示模式
    @MainActor
    public static func snapshot() -> [DisplayTopologyItem] {
        let mainID = CGMainDisplayID()
        let screenNames: [CGDirectDisplayID: String] = Dictionary(
            NSScreen.screens.compactMap { screen in
                guard let id = screen.displayID else { return nil }
                return (id, screen.localizedName)
            },
            uniquingKeysWith: { first, _ in first }
        )

        return activeDisplayIDs().map { id in
            let isBuiltIn = CGDisplayIsBuiltin(id) != 0
            let name = screenNames[id] ?? (isBuiltIn ? L10n.text("MacBook 内置屏") : L10n.interpolate("外接显示器 #{0}", id))
            let currentCGMode = CGDisplayCopyDisplayMode(id)
            let currentKey = currentCGMode.map { modeKey(for: $0) }
            let modes = availableModes(for: id)

            return DisplayTopologyItem(
                id: id,
                name: name,
                isBuiltIn: isBuiltIn,
                isMain: id == mainID,
                isMirrored: CGDisplayIsInMirrorSet(id) != 0,
                currentModeID: currentKey,
                availableModes: modes
            )
        }
    }

    nonisolated static func activeDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    /// 切换指定显示器的分辨率/刷新率模式
    @discardableResult
    public static func applyMode(_ option: DisplayModeOption, to displayID: CGDirectDisplayID) -> Bool {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let cgModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode],
              let targetMode = cgModes.first(where: { $0.ioDisplayModeID == option.ioDisplayModeID }) else {
            return false
        }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        guard CGConfigureDisplayWithDisplayMode(config, displayID, targetMode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// 将指定显示器设为主显示器（平移原主屏坐标使其紧邻不重叠）
    @discardableResult
    public static func setMainDisplay(_ targetID: CGDirectDisplayID) -> Bool {
        let currentMain = CGMainDisplayID()
        guard targetID != currentMain else { return true }

        let targetBounds = CGDisplayBounds(targetID)
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return false }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }

        for id in ids.prefix(Int(count)) {
            let bounds = CGDisplayBounds(id)
            let newX = Int32(bounds.origin.x - targetBounds.origin.x)
            let newY = Int32(bounds.origin.y - targetBounds.origin.y)
            CGConfigureDisplayOrigin(config, id, newX, newY)
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// 切换双屏镜像或扩展模式
    @discardableResult
    public static func setMirroring(enabled: Bool, externalID: CGDirectDisplayID, builtInID: CGDirectDisplayID) -> Bool {
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        let master: CGDirectDisplayID = enabled ? builtInID : kCGNullDirectDisplay
        guard CGConfigureDisplayMirrorOfDisplay(config, externalID, master) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    private static func availableModes(for displayID: CGDirectDisplayID) -> [DisplayModeOption] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let cgModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }

        // 按 (width, height, refreshRate) 去重，优先保留 HiDPI 模式
        var bestBySignature: [String: DisplayModeOption] = [:]
        for mode in cgModes where mode.isUsableForDesktopGUI() && mode.width >= 1024 {
            let hz = Int(mode.refreshRate.rounded())
            let isHiDPI = mode.pixelWidth > mode.width
            let sig = "\(mode.width)x\(mode.height)@\(hz)"
            let candidate = DisplayModeOption(
                id: modeKey(for: mode),
                width: mode.width,
                height: mode.height,
                refreshRate: hz,
                isHiDPI: isHiDPI,
                ioDisplayModeID: mode.ioDisplayModeID
            )
            if let existing = bestBySignature[sig] {
                if !existing.isHiDPI && candidate.isHiDPI {
                    bestBySignature[sig] = candidate
                }
            } else {
                bestBySignature[sig] = candidate
            }
        }

        return bestBySignature.values.sorted { lhs, rhs in
            if lhs.width != rhs.width { return lhs.width > rhs.width }
            if lhs.height != rhs.height { return lhs.height > rhs.height }
            if lhs.refreshRate != rhs.refreshRate { return lhs.refreshRate > rhs.refreshRate }
            return lhs.isHiDPI && !rhs.isHiDPI
        }
    }

    private static func modeKey(for mode: CGDisplayMode) -> String {
        "\(mode.ioDisplayModeID):\(mode.width)x\(mode.height)@\(Int(mode.refreshRate.rounded()))"
    }
}
