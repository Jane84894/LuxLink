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
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .frame(maxHeight: 370)
        } else {
            sectionsStack
        }
    }

    private var sectionsStack: some View {
        VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
            presetsSection
            softwareNightModeSection
            if engine.isNightShiftSupported || engine.isTrueToneSupported || engine.isSystemAdaptiveSupported {
                systemDisplaySection
            }
            if engine.connectedDisplay?.supportsColorGain == true {
                hardwareColorGainSection
            }
        }
    }

    // MARK: - 场景预设

    private var presetsSection: some View {
        LuxSectionCard(
            title: L10n.text("场景预设"),
            systemImage: "wand.and.stars",
            iconTint: .accentColor
        ) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                ForEach(engine.presetStore.presets) { preset in
                    ZStack(alignment: .topTrailing) {
                        LuxSelectableTile(isSelected: isPresetActive(preset)) {
                            engine.applyPreset(preset)
                        } content: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(presetSubtitle(preset))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.trailing, preset.isBuiltIn ? 0 : 18)
                        }

                        if !preset.isBuiltIn {
                            Button {
                                engine.deletePreset(id: preset.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(6)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(L10n.text("删除预设")): \(preset.displayName)")
                            .help(L10n.text("删除预设"))
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                TextField(L10n.text("新预设名称（如：代码深夜）"), text: $newPresetName)
                    .textFieldStyle(.roundedBorder)
                    .font(.subheadline)

                Button(L10n.text("保存当前")) {
                    engine.saveCurrentAsPreset(name: newPresetName)
                    newPresetName = ""
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func isPresetActive(_ preset: DisplayPreset) -> Bool {
        guard preset.syncMode == engine.syncMode,
              preset.nightModeEnabled == engine.isNightModeEnabled,
              preset.contrast == engine.externalContrast,
              preset.subZeroDimming == engine.subZeroDimming else {
            return false
        }
        if preset.syncMode == .manual {
            return preset.externalBrightness == engine.externalBrightness
        }
        return true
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
        LuxSectionCard(
            title: L10n.text("夜间护眼模式（软件降蓝光）"),
            systemImage: "eye",
            iconTint: engine.isNightModeEnabled ? .orange : .secondary,
            accessory: {
                Toggle(L10n.text("夜间护眼模式（软件降蓝光）"), isOn: $engine.isNightModeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        ) {
            LuxSliderRow(
                title: L10n.text("暖色强度"),
                valueText: "\(engine.nightModeWarmth)%",
                value: Binding(
                    get: { Double(engine.nightModeWarmth) },
                    set: { engine.nightModeWarmth = Int($0.rounded()) }
                ),
                range: 0...100,
                step: 1,
                tint: .orange
            )
            .disabled(!engine.isNightModeEnabled)

            Divider()
                .opacity(0.6)

            LuxSwitchRow(
                L10n.text("软件调光与护眼同时作用于内置屏幕"),
                isOn: $engine.applyGammaToAllDisplays
            )
        }
    }

    // MARK: - 系统原生显示联动

    private var systemDisplaySection: some View {
        LuxSectionCard(
            title: L10n.text("系统显示联动"),
            systemImage: "macwindow"
        ) {
            if engine.isNightShiftSupported {
                LuxSwitchRow(
                    L10n.text("系统 Night Shift（夜览）"),
                    isOn: Binding(
                        get: { engine.isNightShiftEnabled },
                        set: { engine.toggleNightShift($0) }
                    )
                )
            }

            if engine.isTrueToneSupported {
                if engine.isNightShiftSupported {
                    Divider()
                        .opacity(0.6)
                }

                LuxSwitchRow(
                    L10n.text("系统 True Tone（原彩显示）"),
                    isOn: Binding(
                        get: { engine.isTrueToneEnabled },
                        set: { engine.toggleTrueTone($0) }
                    )
                )
            }

            if engine.isSystemAdaptiveSupported {
                if engine.isNightShiftSupported || engine.isTrueToneSupported {
                    Divider()
                        .opacity(0.6)
                }

                LuxSwitchRow(
                    L10n.text("内置屏自动环境光补偿"),
                    isOn: Binding(
                        get: { engine.isSystemAdaptiveEnabled },
                        set: { engine.toggleSystemAdaptiveBrightness($0) }
                    )
                )
            }
        }
    }

    // MARK: - 硬件 RGB 增益

    private var hardwareColorGainSection: some View {
        let channels: [(title: String, color: Color, value: Int, apply: (inout HardwareColorGain, Int) -> Void)] = [
            (L10n.text("红 (R)"), .red, engine.externalColorGain.red, { $0.red = $1 }),
            (L10n.text("绿 (G)"), .green, engine.externalColorGain.green, { $0.green = $1 }),
            (L10n.text("蓝 (B)"), .blue, engine.externalColorGain.blue, { $0.blue = $1 })
        ]

        return LuxSectionCard(
            title: L10n.text("硬件 RGB 增益（DDC）"),
            systemImage: "slider.horizontal.3",
            accessory: {
                Button(L10n.text("复位 50")) {
                    engine.resetColorGainToDefault()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }
        ) {
            ForEach(Array(channels.enumerated()), id: \.offset) { _, channel in
                HStack(spacing: 10) {
                    Text(channel.title)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(channel.color)
                        .frame(minWidth: 58, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(channel.value) },
                            set: { newValue in
                                var gain = engine.externalColorGain
                                channel.apply(&gain, Int(newValue.rounded()))
                                engine.setColorGain(gain)
                            }
                        ),
                        in: 0...100,
                        step: 1
                    )
                    .tint(channel.color)
                    .controlSize(.small)
                    .accessibilityLabel(channel.title)
                    .accessibilityValue("\(channel.value)")

                    Text("\(channel.value)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, alignment: .trailing)
                }
            }
        }
    }
}
