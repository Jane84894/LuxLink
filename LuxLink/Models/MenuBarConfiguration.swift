import Foundation

/// 状态栏弹出面板中可自由开关和排序的功能组件标识
public enum MenuBarComponentID: String, Codable, CaseIterable, Identifiable, Sendable {
    case modePicker
    case builtInBrightness
    case externalBrightness
    case quickActions
    case contrast
    case volume
    case nightMode
    case presets
    case inputSource
    case miniCurve
    case wledColorTemperature

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .modePicker: return L10n.text("同步模式切换")
        case .builtInBrightness: return L10n.text("内置屏亮度与零下微调")
        case .externalBrightness: return L10n.text("外接屏综合亮度滑块")
        case .quickActions: return L10n.text("补光与息屏快捷工具")
        case .contrast: return L10n.text("硬件对比度滑块")
        case .volume: return L10n.text("显示器音量滑块")
        case .nightMode: return L10n.text("夜间护眼暖色")
        case .presets: return L10n.text("场景预设快捷栏")
        case .inputSource: return L10n.text("信号输入源切换")
        case .miniCurve: return L10n.text("映射曲线预览图")
        case .wledColorTemperature: return L10n.text("WLED 色温滑块")
        }
    }

    public var subtitle: String {
        switch self {
        case .modePicker: return L10n.text("在联动 / 定时 / 手动之间一键切换")
        case .builtInBrightness: return L10n.text("显示内置屏当前亮度并控制 −/+ 零下压暗")
        case .externalBrightness: return L10n.text("-85% ~ 100% 统一滑块与记录当前校准点")
        case .quickActions: return L10n.text("视频补光灯、外接息屏与全屏清洁遮罩")
        case .contrast: return L10n.text("DDC 0x12 对比度与随亮度联动开关")
        case .volume: return L10n.text("DDC 0x62 音频滑块（显示器支持时显示）")
        case .nightMode: return L10n.text("软件护眼降蓝光开关及色温强度")
        case .presets: return L10n.text("快速点击切换白天 / 夜间 / 自定义场景")
        case .inputSource: return L10n.text("一键切换 HDMI / DisplayPort / USB-C")
        case .miniCurve: return L10n.text("紧凑展示当前双屏映射曲线走势")
        case .wledColorTemperature: return L10n.text("调整局域网 WLED 灯光的冷暖")
        }
    }

    public var systemImage: String {
        switch self {
        case .modePicker: return "slider.horizontal.below.rectangle"
        case .builtInBrightness: return "laptopcomputer"
        case .externalBrightness: return "sun.max.fill"
        case .quickActions: return "bolt.horizontal.circle"
        case .contrast: return "circle.lefthalf.filled"
        case .volume: return "speaker.wave.2"
        case .nightMode: return "eye"
        case .presets: return "wand.and.stars"
        case .inputSource: return "cable.connector"
        case .miniCurve: return "chart.xyaxis.line"
        case .wledColorTemperature: return "lightbulb.led"
        }
    }
}

/// 单个状态栏组件的显示开关与排序条目
public struct MenuBarComponentItem: Codable, Equatable, Identifiable, Sendable {
    public let id: MenuBarComponentID
    public var isVisible: Bool

    public init(id: MenuBarComponentID, isVisible: Bool) {
        self.id = id
        self.isVisible = isVisible
    }
}

/// 状态栏布局快速预设
public enum MenuBarLayoutPreset: String, CaseIterable, Identifiable, Sendable {
    case minimal
    case simplified
    case full

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .minimal: return L10n.text("极简双屏")
        case .simplified: return L10n.text("简洁标准")
        case .full: return L10n.text("全能控制")
        }
    }

    public var description: String {
        switch self {
        case .minimal: return L10n.text("只保留内置屏跟踪与外接亮度滑块")
        case .simplified: return L10n.text("模式、双屏亮度与快捷工具（默认）")
        case .full: return L10n.text("在状态栏中展示对比度、护眼、预设等全套组件")
        }
    }
}

/// 状态栏弹出界面的自定义显示方案（支持独立开关、上下排序与图标文字选项）
public struct MenuBarConfiguration: Codable, Equatable, Sendable {
    public var components: [MenuBarComponentItem]
    public var showBrightnessInMenuBarIcon: Bool
    public var showCompactFooterStatus: Bool

    private enum CodingKeys: String, CodingKey {
        case components
        case showBrightnessInMenuBarIcon
        case showCompactFooterStatus
    }

    public init(
        components: [MenuBarComponentItem],
        showBrightnessInMenuBarIcon: Bool = false,
        showCompactFooterStatus: Bool = true
    ) {
        self.components = Self.normalizedComponents(components)
        self.showBrightnessInMenuBarIcon = showBrightnessInMenuBarIcon
        self.showCompactFooterStatus = showCompactFooterStatus
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawComponents = try container.decodeIfPresent([MenuBarComponentItem].self, forKey: .components) ?? []
        self.components = Self.normalizedComponents(rawComponents)
        self.showBrightnessInMenuBarIcon = try container.decodeIfPresent(Bool.self, forKey: .showBrightnessInMenuBarIcon) ?? false
        self.showCompactFooterStatus = try container.decodeIfPresent(Bool.self, forKey: .showCompactFooterStatus) ?? true
    }

    public func isVisible(_ id: MenuBarComponentID) -> Bool {
        components.first(where: { $0.id == id })?.isVisible ?? false
    }

    public mutating func setVisible(_ visible: Bool, for id: MenuBarComponentID) {
        if let index = components.firstIndex(where: { $0.id == id }) {
            components[index].isVisible = visible
        } else {
            components.append(MenuBarComponentItem(id: id, isVisible: visible))
        }
    }

    public mutating func moveComponent(_ id: MenuBarComponentID, direction: Int) {
        guard let index = components.firstIndex(where: { $0.id == id }) else { return }
        let destination = index + direction
        guard components.indices.contains(destination) else { return }
        components.swapAt(index, destination)
    }

    public mutating func moveComponents(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().map { components[$0] }
        let removedBeforeDest = source.count(where: { $0 < destination })
        for idx in source.sorted(by: >) {
            components.remove(at: idx)
        }
        let targetIndex = max(0, min(components.count, destination - removedBeforeDest))
        components.insert(contentsOf: moving, at: targetIndex)
    }

    public func visibleComponentIDs() -> [MenuBarComponentID] {
        components.filter(\.isVisible).map(\.id)
    }

    public static func preset(_ preset: MenuBarLayoutPreset) -> MenuBarConfiguration {
        let visibleSet: Set<MenuBarComponentID>
        switch preset {
        case .minimal:
            visibleSet = [.builtInBrightness, .externalBrightness]
        case .simplified:
            visibleSet = [.modePicker, .builtInBrightness, .externalBrightness, .quickActions]
        case .full:
            visibleSet = Set(MenuBarComponentID.allCases)
        }

        let orderedIDs: [MenuBarComponentID] = MenuBarComponentID.allCases
        let items = orderedIDs.map { MenuBarComponentItem(id: $0, isVisible: visibleSet.contains($0)) }
        return MenuBarConfiguration(components: items)
    }

    private static func normalizedComponents(_ raw: [MenuBarComponentItem]) -> [MenuBarComponentItem] {
        var seen = Set<MenuBarComponentID>()
        var result: [MenuBarComponentItem] = []

        for item in raw where !seen.contains(item.id) {
            seen.insert(item.id)
            result.append(item)
        }

        let defaultVisible: Set<MenuBarComponentID> = [.modePicker, .builtInBrightness, .externalBrightness, .quickActions]
        for id in MenuBarComponentID.allCases where !seen.contains(id) {
            result.append(MenuBarComponentItem(id: id, isVisible: defaultVisible.contains(id)))
        }
        return result
    }
}


/// Uses actual rendered height, so conditional controls that expand also resize the panel.
struct MenuBarPanelHeight {
    let content: CGFloat
    let screen: CGFloat

    private var limit: CGFloat {
        // Leave room for the popover gap and system chrome beyond the usable desktop.
        max(1, screen.rounded(.down) - 30)
    }

    var height: CGFloat { min(max(1, content.rounded(.up)), limit) }
    var needsScroll: Bool { content.rounded(.up) > limit }
}
