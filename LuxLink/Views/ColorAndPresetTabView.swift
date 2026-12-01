import SwiftUI

/// 「画质与预设」页：夜间软件护眼 Gamma、系统 Night Shift / True Tone、硬件 RGB 增益与一键预设
struct ColorAndPresetTabView: View {
    @Bindable var engine: SyncEngine
    var usesScrollContainer: Bool = true
    @State private var newPresetName = ""

    var body: some View {
        if usesScrollContainer {
            ScrollView {
                sectionsStack
            }
            .frame(maxHeight: 370)
        } else {
            sectionsStack
        }
    }

    private var sectionsStack: some View {
        VStack(alignment: .leading, spacing: 10) {
            presetsSection
            softwareNightModeSection
            systemDisplaySection
            if engine.connectedDisplay?.supportsColorGain == true {
                hardwareColorGainSection
            }
        }
    }

    // MARK: - 场景预设

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.text("场景预设"), systemImage: "wand.and.stars")
                .font(.subheadline.weight(.semibold))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                ForEach(engine.presetStore.presets) { preset in
                    HStack(spacing: 4) {
                        Button {
                            engine.applyPreset(preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.displayName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                Text(presetSubtitle(preset))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)

                        if !preset.isBuiltIn {
                            Button {
                                engine.deletePreset(id: preset.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 8))
                }
            }

            HStack(spacing: 6) {
                TextField(L10n.text("新预设名称（如：代码深夜）"), text: $newPresetName)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button(L10n.text("保存当前")) {
                    engine.saveCurrentAsPreset(name: newPresetName)
                    newPresetName = ""
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func presetSubtitle(_ preset: DisplayPreset) -> String {
        switch preset.syncMode {
        case .synced: return L10n.interpolate("双屏联动 · 对比 {0}%", preset.contrast)
        case .clock: return L10n.interpolate("昼夜定时 · 对比 {0}%", preset.contrast)
        case .manual: return L10n.interpolate("亮 {0}% · 暗 -{1}%", preset.externalBrightness, preset.subZeroDimming)
        }
    }

    // MARK: - 夜间护眼软件 Gamma

    private var softwareNightModeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.text("夜间护眼模式（软件降蓝光）"), systemImage: "eye")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Toggle("", isOn: $engine.isNightModeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L10n.text("暖色强度"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(engine.nightModeWarmth)%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(engine.nightModeWarmth) },
                        set: { engine.nightModeWarmth = Int($0.rounded()) }
                    ),
                    in: 0...100,
                    step: 1
                )
                .controlSize(.small)
                .disabled(!engine.isNightModeEnabled)
            }

            Toggle(L10n.text("软件调光与护眼同时作用于内置屏幕"), isOn: $engine.applyGammaToAllDisplays)
                .toggleStyle(.checkbox)
                .font(.caption)
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 系统原生显示联动

    private var systemDisplaySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.text("系统显示联动"), systemImage: "macwindow")
                .font(.subheadline.weight(.semibold))

            if engine.isNightShiftSupported {
                Toggle(
                    L10n.text("系统 Night Shift（夜览）"),
                    isOn: Binding(
                        get: { engine.isNightShiftEnabled },
                        set: { engine.toggleNightShift($0) }
                    )
                )
                .font(.caption)
            }

            if engine.isTrueToneSupported {
                Toggle(
                    L10n.text("系统 True Tone（原彩显示）"),
                    isOn: Binding(
                        get: { engine.isTrueToneEnabled },
                        set: { engine.toggleTrueTone($0) }
                    )
                )
                .font(.caption)
            }

            if engine.isSystemAdaptiveSupported {
                Toggle(
                    L10n.text("内置屏自动环境光补偿"),
                    isOn: Binding(
                        get: { engine.isSystemAdaptiveEnabled },
                        set: { engine.toggleSystemAdaptiveBrightness($0) }
                    )
                )
                .font(.caption)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 硬件 RGB 增益

    private var hardwareColorGainSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(L10n.text("硬件 RGB 增益（DDC）"), systemImage: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(L10n.text("复位 50")) {
                    engine.resetColorGainToDefault()
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            rgbSliderRow(title: L10n.text("红 (R)"), color: .red, value: engine.externalColorGain.red) { newVal in
                var g = engine.externalColorGain
                g.red = newVal
                engine.setColorGain(g)
            }
            rgbSliderRow(title: L10n.text("绿 (G)"), color: .green, value: engine.externalColorGain.green) { newVal in
                var g = engine.externalColorGain
                g.green = newVal
                engine.setColorGain(g)
            }
            rgbSliderRow(title: L10n.text("蓝 (B)"), color: .blue, value: engine.externalColorGain.blue) { newVal in
                var g = engine.externalColorGain
                g.blue = newVal
                engine.setColorGain(g)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func rgbSliderRow(title: String, color: Color, value: Int, onChange: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.caption.monospacedDigit())
                .foregroundStyle(color)
                .frame(width: 44, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { onChange(Int($0.rounded())) }
                ),
                in: 0...100,
                step: 1
            )
            .controlSize(.small)
            Text("\(value)")
                .font(.caption.monospacedDigit())
                .frame(width: 28, alignment: .trailing)
        }
    }
}
