import Charts
import SwiftUI

/// 根据组件 ID 渲染对应的轻量控制模块（由状态栏自定义配置驱动显隐与顺序）
struct MenuBarWidgetRenderer: View {
    let componentID: MenuBarComponentID
    @Bindable var engine: SyncEngine

    var body: some View {
        switch componentID {
        case .modePicker:
            ModePickerWidget(engine: engine)
        case .builtInBrightness:
            BuiltInBrightnessWidget(engine: engine)
        case .externalBrightness:
            ExternalBrightnessWidget(engine: engine)
        case .quickActions:
            QuickActionsWidget(engine: engine)
        case .contrast:
            ContrastWidget(engine: engine)
        case .volume:
            VolumeWidget(engine: engine)
        case .nightMode:
            NightModeWidget(engine: engine)
        case .presets:
            PresetsCompactWidget(engine: engine)
        case .inputSource:
            InputSourceCompactWidget(engine: engine)
        case .miniCurve:
            MiniCurveWidget(engine: engine)
        }
    }
}

// MARK: - 各个状态栏可配置微件

private struct ModePickerWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("同步模式", selection: $engine.syncMode) {
                ForEach(SyncMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 6) {
                Text(engine.syncMode.shortHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if engine.transitionSpeed != .off {
                    Text(engine.transitionSpeed.displayName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct BuiltInBrightnessWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label("内置屏幕", systemImage: "laptopcomputer")
                    .font(.caption.weight(.semibold))

                if engine.virtualSubZeroBuiltIn < 0 {
                    Text("零下压暗")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.purple.opacity(0.15), in: Capsule())
                }

                Spacer()

                Button {
                    engine.stepBrightnessDown()
                } label: {
                    Image(systemName: "minus")
                        .font(.caption2.weight(.bold))
                        .frame(width: 12, height: 12)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .help("到达 0% 后进入零下压暗（快捷键：⌥F1 / ⌃⌥↓）")

                Button {
                    engine.stepBrightnessUp()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption2.weight(.bold))
                        .frame(width: 12, height: 12)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(engine.virtualSubZeroBuiltIn >= 0 && engine.unifiedExternalBrightness >= 0)
                .help("从零下软件压暗逐步恢复（快捷键：⌥F2 / ⌃⌥↑）")

                Text(String(format: "%.0f%%", engine.effectiveBuiltInBrightness * 100))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(engine.virtualSubZeroBuiltIn < 0 ? .purple : .secondary)
                    .frame(width: 38, alignment: .trailing)
            }

            if engine.virtualSubZeroBuiltIn < 0 {
                ProgressView(value: Double(-engine.virtualSubZeroBuiltIn), total: 0.85)
                    .progressViewStyle(.linear)
                    .tint(.purple)
            } else {
                ProgressView(value: Double(engine.builtInBrightness), total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(.secondary)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct ExternalBrightnessWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label(
                    engine.connectedDisplay?.name ?? "外接屏幕",
                    systemImage: engine.unifiedExternalBrightness < 0 ? "moon.zzz.fill" : "sun.max.fill"
                )
                .font(.caption.weight(.semibold))
                .lineLimit(1)

                Spacer()

                if engine.isDraggingExternalSlider || engine.hasManualPreviewAdjustment {
                    Text("微调中")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.orange.opacity(0.14), in: Capsule())
                }

                Text("\(engine.unifiedExternalBrightness)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(engine.unifiedExternalBrightness < 0 ? .purple : .primary)
                    .frame(width: 42, alignment: .trailing)
            }

            Slider(
                value: Binding(
                    get: { Double(engine.unifiedExternalBrightness) },
                    set: { engine.setManualUnifiedBrightness(Int($0.rounded())) }
                ),
                in: -85...100,
                step: 1,
                onEditingChanged: { engine.setSliderEditing($0) }
            )
            .tint(engine.unifiedExternalBrightness < 0 ? .purple : .accentColor)
            .controlSize(.small)
            .disabled(engine.connectedDisplay == nil && engine.unifiedExternalBrightness >= 0)

            HStack(spacing: 6) {
                Text("硬件 \(engine.externalBrightness)% · 压暗 \(engine.subZeroDimming)%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("校准点 +") {
                    engine.recordCurrentCalibrationPoint()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)

                if engine.hasManualPreviewAdjustment && engine.syncMode != .manual {
                    Button("恢复") {
                        engine.resumeAutoSyncFromPreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct QuickActionsWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        HStack(spacing: 6) {
            Button {
                engine.toggleFacelight()
            } label: {
                Label(
                    engine.isFacelightActive ? "关补光" : "补光灯",
                    systemImage: engine.isFacelightActive ? "flashlight.on.fill" : "flashlight.off.fill"
                )
                .font(.caption)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(engine.isFacelightActive ? .yellow : nil)
            .controlSize(.small)

            Button {
                engine.setBlackOutMode(.externalOnly)
            } label: {
                Label("外接息屏", systemImage: "rectangle.on.rectangle.slash")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(engine.connectedDisplay == nil)

            Button {
                engine.setBlackOutMode(.cleaningAll)
            } label: {
                Label("清洁黑屏", systemImage: "sparkles")
                    .font(.caption)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }
}

private struct ContrastWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("对比度", systemImage: "circle.lefthalf.filled")
                    .font(.caption.weight(.medium))
                Toggle("联动", isOn: $engine.linkContrastToBrightness)
                    .toggleStyle(.checkbox)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(engine.externalContrast)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(engine.externalContrast) },
                    set: { engine.setManualContrast(Int($0.rounded())) }
                ),
                in: 0...100,
                step: 1
            )
            .controlSize(.small)
            .disabled(engine.connectedDisplay == nil)
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct VolumeWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("显示器音量", systemImage: "speaker.wave.2")
                    .font(.caption.weight(.medium))
                Spacer()
                Text("\(engine.externalVolume)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(engine.externalVolume) },
                    set: { engine.setManualVolume(Int($0.rounded())) }
                ),
                in: 0...100,
                step: 1
            )
            .controlSize(.small)
            .disabled(engine.connectedDisplay?.supportsVolume != true)
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct NightModeWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("夜间护眼暖色", systemImage: "eye")
                    .font(.caption.weight(.medium))
                Spacer()
                Text("\(engine.nightModeWarmth)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Toggle("", isOn: $engine.isNightModeEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
            }

            if engine.isNightModeEnabled {
                Slider(
                    value: Binding(
                        get: { Double(engine.nightModeWarmth) },
                        set: { engine.nightModeWarmth = Int($0.rounded()) }
                    ),
                    in: 0...100,
                    step: 1
                )
                .controlSize(.small)
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct PresetsCompactWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("场景预设", systemImage: "wand.and.stars")
                .font(.caption.weight(.medium))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(engine.presetStore.presets) { preset in
                        Button(preset.name) {
                            engine.applyPreset(preset)
                        }
                        .font(.caption2)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct InputSourceCompactWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label("输入源", systemImage: "cable.connector")
                    .font(.caption.weight(.medium))
                Spacer()
                Text(InputSourceOption.label(for: engine.externalInputSource))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                ForEach(InputSourceOption.allCases) { option in
                    let isSelected = engine.externalInputSource == Int(option.rawValue)
                    Button(option.displayName) {
                        engine.switchInputSource(option)
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : nil)
                    .controlSize(.mini)
                    .disabled(engine.connectedDisplay == nil)
                }
            }
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct MiniCurveWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        let samples = engine.calibrationStore.sampledCurvePoints(steps: 44, from: CalibrationPoint.minBuiltIn)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("映射曲线", systemImage: "chart.xyaxis.line")
                    .font(.caption.weight(.medium))
                Spacer()
                Text("\(engine.calibrationStore.curveMode.displayName) · \(engine.calibrationStore.points.count)点")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Chart {
                ForEach(samples) { pt in
                    LineMark(
                        x: .value("内屏", pt.x),
                        y: .value("外屏", pt.y)
                    )
                    .foregroundStyle(Color.accentColor)
                }
                PointMark(
                    x: .value("当前内屏", Double(engine.effectiveBuiltInBrightness * 100)),
                    y: .value("当前外屏", Double(engine.unifiedExternalBrightness))
                )
                .foregroundStyle(.orange)
                .symbolSize(42)
            }
            .chartXScale(domain: -85...100)
            .chartYScale(domain: -85...100)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 68)
        }
        .padding(9)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 10))
    }
}
