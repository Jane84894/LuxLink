import CoreGraphics
import SwiftUI

/// 「屏幕与拓扑」页：输入源切换、昼夜定时设置、多屏分辨率/刷新率切换及主屏/镜像设置
struct DisplayManagementTabView: View {
    @Bindable var engine: SyncEngine
    var usesScrollContainer: Bool = true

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
            inputSourceSection
            clockScheduleSection
            topologySection
        }
    }

    // MARK: - 输入源切换

    private var inputSourceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.text("信号输入源（VCP 0x60）"), systemImage: "cable.connector")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(InputSourceOption.label(for: engine.externalInputSource))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 95), spacing: 6)], spacing: 6) {
                ForEach(InputSourceOption.allCases) { option in
                    let isSelected = engine.externalInputSource == Int(option.rawValue)
                    Button(option.displayName) {
                        engine.switchInputSource(option)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .tint(isSelected ? .accentColor : nil)
                    .controlSize(.small)
                    .disabled(engine.connectedDisplay == nil)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 昼夜定时调光曲线配置

    private var clockScheduleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.text("昼夜定时计划"), systemImage: "clock")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if engine.syncMode == .clock {
                    Text(L10n.text("生效中"))
                        .font(.caption2)
                        .foregroundStyle(.green)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.green.opacity(0.15), in: Capsule())
                }
            }

            HStack {
                Text(L10n.interpolate("白天起点 {0}", formatMinutes(engine.schedule.dayStartMinute)))
                    .font(.caption.monospacedDigit())
                Spacer()
                Stepper("", value: $engine.schedule.dayStartMinute, in: 300...720, step: 30)
                    .labelsHidden()
                    .controlSize(.small)
            }

            HStack {
                Text(L10n.interpolate("夜晚起点 {0}", formatMinutes(engine.schedule.nightStartMinute)))
                    .font(.caption.monospacedDigit())
                Spacer()
                Stepper("", value: $engine.schedule.nightStartMinute, in: 960...1380, step: 30)
                    .labelsHidden()
                    .controlSize(.small)
            }

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.interpolate("白天亮度 {0}%", engine.schedule.dayBrightness))
                        .font(.caption2.monospacedDigit())
                    Slider(
                        value: Binding(
                            get: { Double(engine.schedule.dayBrightness) },
                            set: { engine.schedule.dayBrightness = Int($0.rounded()) }
                        ),
                        in: 10...100,
                        step: 1
                    )
                    .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.interpolate("夜晚亮度 {0}%", engine.schedule.nightBrightness))
                        .font(.caption2.monospacedDigit())
                    Slider(
                        value: Binding(
                            get: { Double(engine.schedule.nightBrightness) },
                            set: { engine.schedule.nightBrightness = Int($0.rounded()) }
                        ),
                        in: 0...80,
                        step: 1
                    )
                    .controlSize(.small)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 显示器分辨率、刷新率与镜像配置

    private var topologySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(L10n.text("分辨率与多屏配置"), systemImage: "display.2")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if engine.topologyItems.count >= 2 {
                    let isMirrored = engine.topologyItems.contains(where: \.isMirrored)
                    Button(isMirrored ? L10n.text("取消镜像") : L10n.text("镜像双屏")) {
                        engine.toggleMirroring(!isMirrored)
                    }
                    .font(.caption)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

            ForEach(engine.topologyItems) { item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: item.isBuiltIn ? "laptopcomputer" : "display")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(item.name)
                            .font(.caption.weight(.medium))
                        if item.isMain {
                            Text(L10n.text("主屏"))
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        Spacer()
                        if !item.isMain {
                            Button(L10n.text("设为主屏")) {
                                engine.setMainDisplay(item.id)
                            }
                            .font(.caption2)
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    if !item.availableModes.isEmpty {
                        Picker(L10n.text("分辨率"), selection: Binding(
                            get: { item.currentModeID ?? item.availableModes.first?.id ?? "" },
                            set: { selectedID in
                                if let mode = item.availableModes.first(where: { $0.id == selectedID }) {
                                    engine.applyDisplayMode(mode, for: item.id)
                                }
                            }
                        )) {
                            ForEach(item.availableModes.prefix(24)) { mode in
                                Text(mode.label).tag(mode.id)
                            }
                        }
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .font(.caption)
                    }
                }
                .padding(8)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func formatMinutes(_ minutes: Int) -> String {
        let h = (minutes / 60) % 24
        let m = minutes % 60
        return String(format: "%02d:%02d", h, m)
    }
}
