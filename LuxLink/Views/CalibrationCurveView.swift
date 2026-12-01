import Charts
import SwiftUI

/// 校准曲线与锚点管理视图（覆盖 -85% 软件压暗至 +100% 硬件背光全区间，支持单调样条平滑与预设模板）
struct CalibrationCurveView: View {
    let points: [CalibrationPoint]
    let sampledCurve: [CurveSamplePoint]
    let curveMode: CalibrationCurveMode
    let currentBuiltIn: Float
    let currentExternal: Int
    let onChangeCurveMode: (CalibrationCurveMode) -> Void
    let onApplyPreset: (CalibrationCurvePreset) -> Void
    let onRemovePoint: (UUID) -> Void
    let onReset: () -> Void

    @State private var isListExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(L10n.text("亮度映射曲线"), systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.semibold))

                Spacer()

                Picker(L10n.text("曲线类型"), selection: Binding(
                    get: { curveMode },
                    set: { onChangeCurveMode($0) }
                )) {
                    ForEach(CalibrationCurveMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.mini)
                .frame(width: 126)
            }

            // 曲线预设快捷模板
            HStack(spacing: 4) {
                ForEach(CalibrationCurvePreset.allCases) { preset in
                    Button(preset.displayName) {
                        onApplyPreset(preset)
                    }
                    .font(.caption2)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isListExpanded.toggle()
                    }
                } label: {
                    Text(isListExpanded ? L10n.text("收起") : L10n.interpolate("锚点({0})", points.count))
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }

            Chart {
                // 0% 硬件/软件压暗分界线
                RuleMark(x: .value(L10n.text("零点"), 0))
                    .foregroundStyle(.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))

                RuleMark(y: .value(L10n.text("零点"), 0))
                    .foregroundStyle(.purple.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))

                ForEach(sampledCurve) { sample in
                    AreaMark(
                        x: .value(L10n.text("内屏"), sample.x),
                        yStart: .value(L10n.text("零基准"), 0),
                        yEnd: .value(L10n.text("外屏"), sample.y),
                        series: .value(L10n.text("序列"), L10n.text("曲线"))
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.18), Color.purple.opacity(0.10)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value(L10n.text("内屏"), sample.x),
                        y: .value(L10n.text("外屏"), sample.y),
                        series: .value(L10n.text("序列"), L10n.text("曲线"))
                    )
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                }

                ForEach(points) { point in
                    PointMark(
                        x: .value(L10n.text("内屏"), Double(point.builtInBrightness * 100)),
                        y: .value(L10n.text("外屏"), Double(point.externalBrightness))
                    )
                    .symbolSize(point.isEndpoint ? 30 : 48)
                    .foregroundStyle(
                        point.externalBrightness < 0 || point.builtInBrightness < 0
                            ? Color.purple
                            : (point.isEndpoint ? Color.secondary : Color.accentColor)
                    )
                }

                // 当前工作点指示线
                RuleMark(x: .value(L10n.text("当前内屏"), Double(currentBuiltIn * 100)))
                    .foregroundStyle(.orange.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                PointMark(
                    x: .value(L10n.text("当前内屏"), Double(currentBuiltIn * 100)),
                    y: .value(L10n.text("当前外屏"), Double(currentExternal))
                )
                .symbolSize(64)
                .foregroundStyle(.orange)
            }
            .chartXScale(domain: -85...100)
            .chartYScale(domain: -85...100)
            .chartXAxis {
                AxisMarks(values: [-85, -40, 0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)%").font(.caption2)
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [-85, -40, 0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Int.self) {
                            Text("\(v)").font(.caption2)
                        }
                    }
                }
            }
            .frame(height: 132)
            .padding(.top, 2)

            if isListExpanded {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(points) { point in
                            HStack(spacing: 8) {
                                Text(String(format: L10n.text("内屏 %3.0f%%"), point.builtInBrightness * 100))
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 76, alignment: .leading)

                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)

                                Text(L10n.interpolate("外屏 {0}%", point.externalBrightness))
                                    .font(.caption.monospacedDigit())
                                    .fontWeight(.medium)
                                    .foregroundStyle(point.externalBrightness < 0 ? .purple : .primary)

                                Spacer()

                                if point.isEndpoint {
                                    Text(L10n.text("端点"))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                } else {
                                    if point.builtInBrightness < 0 || point.externalBrightness < 0 {
                                        Text(L10n.text("软压暗"))
                                            .font(.caption2)
                                            .foregroundStyle(.purple)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(.purple.opacity(0.14), in: Capsule())
                                    }
                                    Button {
                                        onRemovePoint(point.id)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.text("删除此校准点"))
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
                .frame(maxHeight: 96)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}
