import CoreGraphics
import SwiftUI

struct DisplayCalibrationSelection: Identifiable {
    let id: CGDirectDisplayID
    let name: String
}

struct AutomaticBrightnessHoldControl: View {
    let engine: SyncEngine

    var body: some View {
        if let until = engine.automaticHoldUntil {
            HStack {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(L10n.text("亮度保持中"))
                Text(until, style: .time)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.text("恢复自动调光")) { engine.resumeAutomaticDimming() }
                    .buttonStyle(.glass)
            }
            .font(.caption)
            .controlSize(.small)
        } else if engine.canAdjustExternalBrightness || !engine.externalGroup.displays.isEmpty {
            Menu {
                ForEach([15, 30, 60], id: \.self) { duration in
                    Button(L10n.interpolate("保持 {0} 分钟", duration)) {
                        engine.pauseAutomaticDimming(minutes: duration)
                    }
                }
            } label: {
                Label(L10n.text("临时保持亮度"), systemImage: "pause.circle")
                    .font(.caption)
            }
            .fixedSize()
            .controlSize(.small)
        }
    }
}

struct DisplayBrightnessMenuControls: View {
    let engine: SyncEngine
    @State private var expanded = false

    var body: some View {
        if !engine.externalGroup.displays.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        GroupBrightnessSlider(engine: engine)
                        if let name = engine.externalBrightnessDisplayName {
                            DisplayBrightnessSlider(name: name, brightness: engine.unifiedExternalBrightness,
                                                    change: engine.setManualUnifiedBrightness)
                        }
                        ForEach(engine.externalGroup.displays) { display in
                            DisplayBrightnessSlider(name: display.name, brightness: display.brightness,
                                                    isEnabled: display.channel != .scanning) {
                                engine.setSecondaryBrightness($0, for: display)
                            }
                        }
                    }
                    .padding(.vertical, 5)
                }
                .frame(maxHeight: 210)
            } label: {
                Label(L10n.text("多屏亮度"), systemImage: "display.2")
                    .font(.caption.weight(.medium))
            }
        }
    }
}

struct DisplayBrightnessProfilesSection: View {
    let engine: SyncEngine
    @State private var calibration: DisplayCalibrationSelection?

    var body: some View {
        if let id = engine.primaryTopologyID,
           let item = engine.topologyItems.first(where: { $0.id == id }), !item.isMirrored {
            LuxSectionCard(title: L10n.text("显示器亮度配置"), systemImage: "display.2") {
                if !engine.externalGroup.displays.isEmpty {
                    GroupBrightnessSlider(engine: engine)
                    Divider()
                }
                DisplayBrightnessProfileRow(
                    name: item.name, channel: engine.connectedDisplay != nil ? .hardware : engine.softwareBrightnessDisplay != nil ? .software : .scanning,
                    profile: engine.primaryBrightnessProfile, brightness: engine.unifiedExternalBrightness,
                    canCalibrate: engine.canCalibrateDisplay(id), changeBrightness: engine.setManualUnifiedBrightness,
                    configure: engine.configurePrimaryProfile,
                    calibrate: { calibration = .init(id: id, name: item.name) }
                )
                ForEach(engine.externalGroup.displays) { display in
                    Divider()
                    DisplayBrightnessProfileRow(
                        name: display.name, channel: display.channel, profile: engine.externalGroup.profile(for: display),
                        brightness: display.brightness, canCalibrate: engine.canCalibrateDisplay(display.id),
                        changeBrightness: { engine.setSecondaryBrightness($0, for: display) },
                        configure: { engine.configureSecondaryDisplay(display, change: $0) },
                        calibrate: { calibration = .init(id: display.id, name: display.name) }
                    )
                }
            }
            .sheet(item: $calibration) { selection in
                GuidedCalibrationView(engine: engine, selection: selection)
            }
        }
    }
}

private struct GroupBrightnessSlider: View {
    let engine: SyncEngine

    var body: some View {
        DisplayBrightnessSlider(
            name: L10n.text("分组亮度"), brightness: engine.groupBrightness,
            isEnabled: (engine.canAdjustExternalBrightness && engine.primaryBrightnessProfile.isInGroup)
                || engine.externalGroup.displays.contains(where: { $0.channel != .scanning && engine.externalGroup.profile(for: $0).isInGroup }),
            change: engine.setGroupBrightness
        )
    }
}

private struct DisplayBrightnessSlider: View {
    let name: String
    let brightness: Int
    var isEnabled = true
    let change: (Int) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(name)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 128, alignment: .leading)
            Slider(value: Binding(get: { Double(brightness) }, set: { change(Int($0.rounded())) }), in: -85...100, step: 1)
                .accessibilityLabel(name)
                .accessibilityValue("\(brightness)%")
            Text("\(brightness)%")
                .monospacedDigit()
                .frame(minWidth: 40, alignment: .trailing)
        }
        .font(.caption)
        .disabled(!isEnabled)
    }
}

private struct DisplayBrightnessProfileRow: View {
    let name: String
    let channel: ExternalBrightnessGroup.Display.Channel
    let profile: DisplayBrightnessProfile
    let brightness: Int
    let canCalibrate: Bool
    let changeBrightness: (Int) -> Void
    let configure: ((inout DisplayBrightnessProfile) -> Void) -> Void
    let calibrate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(name).font(.subheadline.weight(.semibold))
                Spacer()
                Text(channelLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            DisplayBrightnessSlider(name: L10n.text("Brightness"), brightness: brightness,
                                    isEnabled: channel != .scanning, change: changeBrightness)
            HStack {
                Picker(L10n.text("同步模式"), selection: value(\.mode)) {
                    ForEach(SyncMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                }
                .fixedSize()
                Spacer()
                Button(L10n.text("双屏校准向导"), action: calibrate)
                    .buttonStyle(.glass)
                    .disabled(!canCalibrate)
                    .help(L10n.text("校准需要启用内置屏并使用扩展显示"))
            }
            Stepper(value: value(\.minimumBrightness), in: -85...100) {
                Text(L10n.interpolate("最低亮度 {0}%", profile.minimumBrightness))
            }
            Toggle(L10n.text("加入亮度组"), isOn: value(\.isInGroup))
            if profile.isInGroup {
                Stepper(value: value(\.groupOffset), in: -50...50) {
                    Text(L10n.interpolate("分组偏移 {0}%", profile.groupOffset))
                }
            }
        }
        .controlSize(.small)
    }

    private var channelLabel: String {
        switch channel {
        case .scanning: L10n.text("正在检测调光通道")
        case .hardware: L10n.text("DDC 硬件调光")
        case .software: L10n.text("软件调光")
        }
    }

    private func value<T>(_ keyPath: WritableKeyPath<DisplayBrightnessProfile, T>) -> Binding<T> {
        Binding(get: { profile[keyPath: keyPath] }, set: { newValue in configure { $0[keyPath: keyPath] = newValue } })
    }
}
