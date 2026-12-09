import AppKit
import CoreGraphics
import Darwin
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

    // Never select a target unless the built-in panel is part of the active,
    // non-mirrored desktop. This is also used with synthetic snapshots in tests.
    static func internalOnlyTargets(
        active: [CGDirectDisplayID], builtIn: Set<CGDirectDisplayID>, mirrored: Set<CGDirectDisplayID>
    ) -> [CGDirectDisplayID] {
        guard active.contains(where: builtIn.contains),
              active.allSatisfy({ !mirrored.contains($0) }) else { return [] }
        return active.filter { !builtIn.contains($0) }
    }

    static func internalOnlyTargets() -> [CGDirectDisplayID] {
        let active = activeDisplayIDs()
        return internalOnlyTargets(
            active: active,
            builtIn: Set(active.filter { CGDisplayIsBuiltin($0) != 0 }),
            mirrored: Set(active.filter { CGDisplayIsInMirrorSet($0) != 0 })
        )
    }

    private typealias ConfigureEnabled = @convention(c) (CGDisplayConfigRef, CGDirectDisplayID, Bool) -> CGError
    private static let configureEnabled: ConfigureEnabled? = {
        guard let handle = dlopen(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL
        ), let symbol = dlsym(handle, "CGSConfigureDisplayEnabled") else { return nil }
        // Keep the system framework loaded for the lifetime of this function pointer.
        return unsafeBitCast(symbol, to: ConfigureEnabled.self)
    }()

    private typealias ListKnownDisplays = @convention(c) (
        UInt32, UnsafeMutablePointer<CGDirectDisplayID>, UnsafeMutablePointer<UInt32>
    ) -> CGError
    private static let listKnownDisplays: ListKnownDisplays? = {
        guard let handle = dlopen(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY | RTLD_LOCAL
        ), let symbol = dlsym(handle, "CGSGetDisplayList") else { return nil }
        return unsafeBitCast(symbol, to: ListKnownDisplays.self)
    }()

    static var supportsInternalOnlyMode: Bool { configureEnabled != nil && listKnownDisplays != nil }

    static func identity(for displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    struct RecoveryIdentity: Codable, Hashable, Sendable {
        let uuid: String?
        let vendor: UInt32
        let model: UInt32
        let serial: UInt32

        init(uuid: String?, vendor: UInt32, model: UInt32, serial: UInt32) {
            self.uuid = uuid
            self.vendor = vendor
            self.model = model
            self.serial = serial
        }

        init?(display id: CGDirectDisplayID) {
            guard CGDisplayIsBuiltin(id) == 0 else { return nil }
            let vendor = CGDisplayVendorNumber(id), model = CGDisplayModelNumber(id)
            guard vendor != 0, model != 0 else { return nil }
            self.init(uuid: DisplayTopologyService.identity(for: id), vendor: vendor,
                      model: model, serial: CGDisplaySerialNumber(id))
        }

        // Prefer the UUID where macOS still exposes it. When the signal switch
        // changes the UUID/ID, allow a unique physically matching display only.
        func match(in candidates: [CGDirectDisplayID: RecoveryIdentity]) -> CGDirectDisplayID? {
            let physical = candidates.filter {
                $0.value.vendor == vendor && $0.value.model == model
                    && (serial == 0 || $0.value.serial == serial)
            }
            if let uuid {
                let exact = physical.filter { $0.value.uuid == uuid }
                if exact.count == 1 { return exact.first?.key }
            }
            return physical.count == 1 ? physical.first?.key : nil
        }
    }

    static func resolveRecoveryIDs(_ requested: [RecoveryIdentity]) -> [CGDirectDisplayID]? {
        guard !requested.isEmpty else { return nil }
        let candidates = Dictionary(uniqueKeysWithValues: Set(knownExternalDisplayIDs()).compactMap { id in
            RecoveryIdentity(display: id).map { (id, $0) }
        })
        let result = requested.compactMap { $0.match(in: candidates) }
        guard result.count == requested.count, Set(result).count == requested.count else { return nil }
        return result
    }

    // Run restoration from a fresh process, separate from the app that made the
    // original app-scoped disable. Keep the live WindowServer recovery path identical to the CLI.
    static func restoreInHelper(_ requested: [RecoveryIdentity], completion: @escaping @Sendable (Bool) -> Void) {
        guard let executable = Bundle.main.executableURL,
              let data = try? JSONEncoder().encode(requested) else { completion(false); return }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--restore-desktop", data.base64EncodedString()]
        process.terminationHandler = { child in completion(child.terminationStatus == 0) }
        do { try process.run() } catch { completion(false) }
    }

    // A soft-disconnected display is deliberately absent from the public online list.
    // Enumerate WindowServer's known displays again before each restore; reject phantom rows.
    static func knownExternalDisplayIDs() -> [CGDirectDisplayID] {
        guard let listKnownDisplays else { return [] }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 64)
        guard listKnownDisplays(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).filter {
            CGDisplayIsBuiltin($0) == 0 && CGDisplayVendorNumber($0) != 0 && CGDisplayModelNumber($0) != 0
        }
    }

    // Disabling a display here removes its desktop; it is not DDC power or dimming.
    // App-only scope avoids changing the saved layout across app launches.
    @MainActor
    static func setDesktopEnabled(_ enabled: Bool, displayIDs: [CGDirectDisplayID]) -> Bool {
        guard let configureEnabled, !displayIDs.isEmpty,
              displayIDs.allSatisfy({ CGDisplayIsBuiltin($0) == 0 }) else { return false }
        if !enabled {
            guard supportsInternalOnlyMode, Set(displayIDs).isSubset(of: Set(knownExternalDisplayIDs())) else {
                return false
            }
            let targets = internalOnlyTargets()
            guard !targets.isEmpty, Set(targets) == Set(displayIDs) else { return false }
        }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for id in displayIDs {
            guard configureEnabled(config, id, enabled) == .success else {
                CGCancelDisplayConfiguration(config)
                return false
            }
        }
        return CGCompleteDisplayConfiguration(config, enabled ? .forSession : .forAppOnly) == .success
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
