import AppIntents
import Foundation

struct SetExternalDisplayBrightnessIntent: AppIntent {
    static let title: LocalizedStringResource = "Set External Display Brightness"
    static let description = IntentDescription("Sets the brightness of the primary external display. Negative values continue dimming below zero.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Brightness", default: 50, inclusiveRange: (-85, 100))
    var brightness: Int

    @Dependency private var engine: SyncEngine

    static var parameterSummary: some ParameterSummary {
        Summary("Set external display brightness to \(\.$brightness)%")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard (CalibrationPoint.minExternal...CalibrationPoint.maxExternal).contains(brightness) else {
            throw DisplayShortcutError.invalidBrightness
        }
        try await waitForDisplayDetection(engine)
        guard engine.canAdjustExternalBrightness else { throw DisplayShortcutError.displayUnavailable }
        engine.setManualUnifiedBrightness(brightness)
        return .result()
    }
}

struct ApplyDisplayPresetIntent: AppIntent {
    static let title: LocalizedStringResource = "Apply Display Preset"
    static let description = IntentDescription("Applies a built-in or custom LuxLink display preset.")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "Display Preset") var preset: DisplayPresetShortcutEntity
    @Dependency private var engine: SyncEngine

    static var parameterSummary: some ParameterSummary {
        Summary("Apply \(\.$preset)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        try await waitForDisplayDetection(engine)
        guard let currentPreset = engine.presetStore.presets.first(where: { $0.name == preset.id }) else {
            throw DisplayShortcutError.presetUnavailable
        }
        engine.applyPreset(currentPreset)
        return .result()
    }
}

struct DisplayPresetShortcutEntity: AppEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Display Preset")
    static let defaultQuery = DisplayPresetShortcutQuery()

    let id: String
    let displayName: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(displayName)") }

    init(_ preset: DisplayPreset) {
        // Built-in preset UUIDs and UUIDs replaced when saving by name are not stable.
        id = preset.name
        displayName = preset.displayName
    }
}

struct DisplayPresetShortcutQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [DisplayPresetShortcutEntity] {
        let options = await currentPresets()
        return identifiers.compactMap { id in options.first(where: { $0.id == id }) }
    }

    func entities(matching string: String) async throws -> [DisplayPresetShortcutEntity] {
        await currentPresets().filter {
            string.isEmpty || $0.displayName.localizedCaseInsensitiveContains(string)
                || $0.id.localizedCaseInsensitiveContains(string)
        }
    }

    func suggestedEntities() async throws -> [DisplayPresetShortcutEntity] {
        await currentPresets()
    }

    @MainActor
    private func currentPresets() -> [DisplayPresetShortcutEntity] {
        var names: Set<String> = []
        return PresetStore().presets.filter { names.insert($0.name).inserted }.map(DisplayPresetShortcutEntity.init)
    }
}

@MainActor
private func waitForDisplayDetection(_ engine: SyncEngine) async throws {
    // A shortcut can launch the menu bar app while the initial hardware probe is still in progress.
    let deadline = ContinuousClock.now + .seconds(4)
    while !engine.canAdjustExternalBrightness && engine.topologyItems.contains(where: { !$0.isBuiltIn })
        && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
    }
    try Task.checkCancellation()
}

private enum DisplayShortcutError: LocalizedError {
    case invalidBrightness
    case displayUnavailable
    case presetUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidBrightness: L10n.text("亮度必须在 -85% 到 100% 之间")
        case .displayUnavailable: L10n.text("未检测到可调光的外接显示器")
        case .presetUnavailable: L10n.text("此场景预设已不存在")
        }
    }
}
