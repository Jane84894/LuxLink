import Foundation
import Observation

/// 场景预设仓库：内置常用场景预设并支持自定义预设的 JSON 持久化
@Observable
public final class PresetStore {
    public static let defaultStorageKey = "LuxLink.presets.v1"

    public private(set) var presets: [DisplayPreset]

    private let userDefaults: UserDefaults
    private let storageKey: String

    public init(
        userDefaults: UserDefaults = .standard,
        storageKey: String = PresetStore.defaultStorageKey
    ) {
        self.userDefaults = userDefaults
        self.storageKey = storageKey
        self.presets = Self.loadPresets(from: userDefaults, key: storageKey)
    }

    public static var builtInPresets: [DisplayPreset] {
        [
            DisplayPreset(
                name: "白天办公",
                isBuiltIn: true,
                syncMode: .synced,
                externalBrightness: 75,
                contrast: 85,
                volume: 50,
                subZeroDimming: 0,
                nightModeEnabled: false,
                nightModeWarmth: 55
            ),
            DisplayPreset(
                name: "夜间护眼",
                isBuiltIn: true,
                syncMode: .manual,
                externalBrightness: 18,
                contrast: 68,
                volume: 30,
                subZeroDimming: 30,
                nightModeEnabled: true,
                nightModeWarmth: 65
            ),
            DisplayPreset(
                name: "影音高对比",
                isBuiltIn: true,
                syncMode: .manual,
                externalBrightness: 90,
                contrast: 95,
                volume: 65,
                subZeroDimming: 0,
                nightModeEnabled: false,
                nightModeWarmth: 55
            )
        ]
    }

    /// 保存新预设或更新同名预设
    public func savePreset(_ preset: DisplayPreset) {
        if let idx = presets.firstIndex(where: { $0.id == preset.id || $0.name == preset.name }) {
            let existing = presets[idx]
            var updated = preset
            if existing.isBuiltIn {
                updated.isBuiltIn = true
            }
            presets[idx] = updated
        } else {
            presets.append(preset)
        }
        persist()
    }

    /// 删除指定自定义预设（内置预设保留）
    public func deletePreset(id: UUID) {
        guard let idx = presets.firstIndex(where: { $0.id == id }), !presets[idx].isBuiltIn else {
            return
        }
        presets.remove(at: idx)
        persist()
    }

    /// 用导入配置替换全部预设，并确保至少保留有效条目
    public func replacePresets(_ newPresets: [DisplayPreset]) {
        presets = newPresets.isEmpty ? Self.builtInPresets : newPresets
        persist()
    }

    /// 恢复为出厂内置预设
    public func resetToBuiltIn() {
        presets = Self.builtInPresets
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        userDefaults.set(data, forKey: storageKey)
    }

    private static func loadPresets(from defaults: UserDefaults, key: String) -> [DisplayPreset] {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode([DisplayPreset].self, from: data),
              !decoded.isEmpty else {
            return builtInPresets
        }
        return decoded
    }
}
