import CoreGraphics
import SwiftUI

/// 「屏幕与拓扑」页：输入源切换、昼夜定时设置、24 小时亮度预览条与多屏分辨率/刷新率切换
struct DisplayManagementTabView: View {
    @Bindable var engine: SyncEngine
    var usesScrollContainer: Bool = true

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
            DisplayBrightnessProfilesSection(engine: engine)
            inputSourceSection
            clockScheduleSection
            topologySection
        }
    }

    // MARK: - 输入源切换

    private var inputSourceSection: some View {
        LuxSectionCard(
            title: L10n.text("信号输入源（VCP 0x60）"),
            systemImage: "cable.connector",
            accessory: {
                LuxStatusBadge(
                    InputSourceOption.label(for: engine.externalInputSource),
                    tint: engine.connectedDisplay == nil ? .secondary : .accentColor
                )
            }
        ) {
            Button {
                engine.toggleInternalOnly()
            } label: {
                Label(
                    engine.hasSuspendedDesktopDisplays ? L10n.text("恢复外接屏") : L10n.text("仅使用内置屏"),
                    systemImage: engine.hasSuspendedDesktopDisplays ? "display.2" : "laptopcomputer"
                )
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(!engine.canToggleInternalOnly)
            Text(L10n.text("暂时从 Mac 桌面移除外接屏，不关闭显示器电源。切回 Mac 输入源后可恢复。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                ForEach(engine.inputSourceVisibility.visibleOptions) { option in
                    let isSelected = engine.externalInputSource == Int(option.rawValue)
                    LuxSelectableTile(isSelected: isSelected, tint: .accentColor) {
                        engine.switchInputSource(option)
                    } content: {
                        HStack(spacing: 6) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "cable.connector")
                                .font(.caption.weight(.semibold))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)

                            Text(option.displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                    }
                    .disabled(engine.connectedDisplay == nil)
                }
            }

            if engine.inputSourceVisibility.visibleOptions.isEmpty {
                Text(L10n.text("已隐藏全部输入源快捷按钮"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("显示哪些输入源"))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.text("关闭不需要的接口，可同时从这里和顶部菜单隐藏。不影响当前输入。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 8)], alignment: .leading, spacing: 8) {
                    ForEach(InputSourceOption.allCases) { option in
                        Toggle(option.displayName, isOn: Binding(
                            get: { engine.inputSourceVisibility.isVisible(option) },
                            set: { engine.setInputSourceVisible(option, visible: $0) }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                }
            }
        }
    }

    // MARK: - 昼夜定时调光曲线配置

    private var clockScheduleSection: some View {
        LuxSectionCard(
            title: L10n.text("昼夜定时计划"),
            systemImage: "clock",
            iconTint: engine.syncMode == .clock ? .green : .accentColor,
            accessory: {
                if engine.syncMode == .clock {
                    LuxStatusBadge(L10n.text("生效中"), tint: .green, showsDot: true)
                }
            }
        ) {
            Schedule24HourPreviewBar(schedule: engine.schedule)

            Divider()
                .opacity(0.6)

            HStack(spacing: 10) {
                Text(L10n.interpolate("白天起点 {0}", formatMinutes(engine.schedule.dayStartMinute)))
                    .font(.subheadline.monospacedDigit().weight(.medium))
                Spacer(minLength: 8)
                Stepper(
                    L10n.interpolate("白天起点 {0}", formatMinutes(engine.schedule.dayStartMinute)),
                    value: $engine.schedule.dayStartMinute,
                    in: 300...720,
                    step: 30
                )
                .labelsHidden()
                .controlSize(.small)
            }

            Divider()
                .opacity(0.6)

            HStack(spacing: 10) {
                Text(L10n.interpolate("夜晚起点 {0}", formatMinutes(engine.schedule.nightStartMinute)))
                    .font(.subheadline.monospacedDigit().weight(.medium))
                Spacer(minLength: 8)
                Stepper(
                    L10n.interpolate("夜晚起点 {0}", formatMinutes(engine.schedule.nightStartMinute)),
                    value: $engine.schedule.nightStartMinute,
                    in: 960...1380,
                    step: 30
                )
                .labelsHidden()
                .controlSize(.small)
            }

            Divider()
                .opacity(0.6)

            HStack(alignment: .top, spacing: 16) {
                LuxSliderRow(
                    title: scheduleSliderTitle(for: "白天亮度 {0}%"),
                    valueText: "\(engine.schedule.dayBrightness)%",
                    value: Binding(
                        get: { Double(engine.schedule.dayBrightness) },
                        set: { engine.schedule.dayBrightness = Int($0.rounded()) }
                    ),
                    range: 10...100,
                    step: 1,
                    tint: .orange
                )

                LuxSliderRow(
                    title: scheduleSliderTitle(for: "夜晚亮度 {0}%"),
                    valueText: "\(engine.schedule.nightBrightness)%",
                    value: Binding(
                        get: { Double(engine.schedule.nightBrightness) },
                        set: { engine.schedule.nightBrightness = Int($0.rounded()) }
                    ),
                    range: 0...80,
                    step: 1,
                    tint: .indigo
                )
            }
        }
    }

    // MARK: - 显示器分辨率、刷新率与镜像配置

    private var topologySection: some View {
        LuxSectionCard(
            title: L10n.text("分辨率与多屏配置"),
            systemImage: "display.2",
            accessory: {
                if engine.topologyItems.count >= 2 {
                    let isMirrored = engine.topologyItems.contains(where: \.isMirrored)
                    Button(isMirrored ? L10n.text("取消镜像") : L10n.text("镜像双屏")) {
                        engine.toggleMirroring(!isMirrored)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        ) {
            ForEach(engine.topologyItems) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: item.isBuiltIn ? "laptopcomputer" : "display")
                            .font(.subheadline)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(item.isMain ? Color.accentColor : .secondary)

                        Text(item.name)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)

                        if item.isMain {
                            LuxStatusBadge(L10n.text("主屏"), tint: .accentColor)
                        }

                        Spacer(minLength: 8)

                        if !item.isMain {
                            Button(L10n.text("设为主屏")) {
                                engine.setMainDisplay(item.id)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                        }
                    }

                    if !item.availableModes.isEmpty {
                        LabeledContent(L10n.text("分辨率")) {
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
                            .labelsHidden()
                            .controlSize(.small)
                        }
                        .font(.caption)
                    }
                }
                .padding(10)
                .luxInnerRowSurface()
            }
        }
    }

    private func formatMinutes(_ minutes: Int) -> String {
        let h = (minutes / 60) % 24
        let m = minutes % 60
        return String(format: "%02d:%02d", h, m)
    }

    private func scheduleSliderTitle(for key: String) -> String {
        L10n.render(L10n.text(key), arguments: [""])
            .replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}

/// 24 小时昼夜亮度色带与连续曲线预览条（全天 0..<1440 分钟实时采样，包含跨午夜平滑过渡）
private struct Schedule24HourPreviewBar: View {
    let schedule: BrightnessSchedule

    var body: some View {
        let samples = (0..<1440).map { minute in
            schedule.evaluate(minuteOfDay: minute).brightness
        }
        let nowComponents = Calendar.current.dateComponents([.hour, .minute], from: Date())
        let nowMinute = ((nowComponents.hour ?? 0) * 60 + (nowComponents.minute ?? 0)) % 1440
        let nowBrightness = samples[nowMinute]
        let previewShape = ConcentricRectangle(
            corners: .concentric(minimum: .fixed(LuxDesignMetrics.innerMinimumRadius)),
            isUniform: true
        )

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L10n.text("24 小时亮度曲线预览"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                Text("\(schedule.nightBrightness)% – \(schedule.dayBrightness)% · \(nowBrightness)%")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Canvas { context, size in
                guard size.width > 4, size.height > 8 else { return }

                let totalMinutes = samples.count
                let minB = Double(min(schedule.dayBrightness, schedule.nightBrightness))
                let maxB = Double(max(schedule.dayBrightness, schedule.nightBrightness))
                let span = max(1.0, maxB - minB)

                // 绘制每 4 分钟一个渐变色带切片，体现夜晚靛紫 -> 黎明/黄昏暖橙 -> 白昼明黄过渡
                let step = 4
                for minute in stride(from: 0, to: totalMinutes, by: step) {
                    let b = Double(samples[minute])
                    let t = min(max((b - minB) / span, 0), 1)
                    let x0 = CGFloat(minute) / CGFloat(totalMinutes) * size.width
                    let x1 = CGFloat(min(totalMinutes, minute + step)) / CGFloat(totalMinutes) * size.width
                    let sliceRect = CGRect(x: x0, y: 0, width: max(1, x1 - x0 + 0.5), height: size.height)
                    context.fill(Path(sliceRect), with: .color(gradientColor(forDayRatio: t)))
                }

                // 叠加 0...100% 连续亮度曲线
                let verticalInset: CGFloat = 6
                let usableHeight = max(4, size.height - verticalInset * 2)
                var curvePath = Path()
                var areaPath = Path()

                for minute in stride(from: 0, to: totalMinutes, by: 4) {
                    let x = CGFloat(minute) / CGFloat(totalMinutes - 1) * size.width
                    let normalized = CGFloat(samples[minute]) / 100.0
                    let y = size.height - verticalInset - normalized * usableHeight
                    let pt = CGPoint(x: x, y: y)
                    if minute == 0 {
                        curvePath.move(to: pt)
                        areaPath.move(to: CGPoint(x: 0, y: size.height))
                        areaPath.addLine(to: pt)
                    } else {
                        curvePath.addLine(to: pt)
                        areaPath.addLine(to: pt)
                    }
                }

                let lastY = size.height - verticalInset - (CGFloat(samples[totalMinutes - 1]) / 100.0) * usableHeight
                let endPt = CGPoint(x: size.width, y: lastY)
                curvePath.addLine(to: endPt)
                areaPath.addLine(to: endPt)
                areaPath.addLine(to: CGPoint(x: size.width, y: size.height))
                areaPath.closeSubpath()

                context.fill(areaPath, with: .color(Color.accentColor.opacity(0.14)))
                context.stroke(
                    curvePath,
                    with: .color(Color.primary.opacity(0.75)),
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
                )

                // 当前时刻指示线与圆点
                let nowX = CGFloat(nowMinute) / CGFloat(totalMinutes - 1) * size.width
                let nowY = size.height - verticalInset - (CGFloat(nowBrightness) / 100.0) * usableHeight
                var nowLine = Path()
                nowLine.move(to: CGPoint(x: nowX, y: 2))
                nowLine.addLine(to: CGPoint(x: nowX, y: size.height - 2))
                context.stroke(nowLine, with: .color(Color.orange.opacity(0.85)), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))

                let dotRect = CGRect(x: nowX - 3.5, y: nowY - 3.5, width: 7, height: 7)
                context.fill(Path(ellipseIn: dotRect), with: .color(.orange))
            }
            .frame(height: 44)
            .clipShape(previewShape)
            .overlay(
                previewShape.stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            HStack {
                ForEach(["00:00", "06:00", "12:00", "18:00", "24:00"], id: \.self) { label in
                    Text(label)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if label != "24:00" {
                        Spacer()
                    }
                }
            }
        }
    }

    private func gradientColor(forDayRatio t: Double) -> Color {
        // 0.0 (夜) -> indigo, 0.5 (过渡) -> orange, 1.0 (昼) -> yellow/amber
        let r: Double
        let g: Double
        let b: Double
        let alpha: Double
        if t < 0.5 {
            let k = t * 2.0
            r = 0.34 + (0.95 - 0.34) * k
            g = 0.33 + (0.58 - 0.33) * k
            b = 0.84 + (0.20 - 0.84) * k
            alpha = 0.24 + 0.06 * k
        } else {
            let k = (t - 0.5) * 2.0
            r = 0.95 + (1.00 - 0.95) * k
            g = 0.58 + (0.82 - 0.58) * k
            b = 0.20 + (0.28 - 0.20) * k
            alpha = 0.30
        }
        return Color(red: r, green: g, blue: b).opacity(alpha)
    }
}
