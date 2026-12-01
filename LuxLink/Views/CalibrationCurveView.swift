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
    var isEmbeddedInCard: Bool = true

    @State private var isListExpanded = true

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Label(L10n.text("亮度映射曲线"), systemImage: "chart.xyaxis.line")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Spacer(minLength: 8)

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
                .controlSize(.small)
                .fixedSize()
            }

            // 曲线预设快捷模板与锚点折叠/复位控制
            HStack(alignment: .top, spacing: 8) {
                GlassEffectContainer(spacing: 6) {
                    LuxSettingsFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(CalibrationCurvePreset.allCases) { preset in
                            Button(preset.displayName) {
                                onApplyPreset(preset)
                            }
                            .font(.caption2.weight(.medium))
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                        }
                    }
                }

                Spacer(minLength: 4)

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            withAnimation(.snappy(duration: 0.2)) {
                                isListExpanded.toggle()
                            }
                        } label: {
                            Label(
                                isListExpanded ? L10n.text("收起") : L10n.interpolate("锚点({0})", points.count),
                                systemImage: isListExpanded ? "chevron.up" : "chevron.down"
                            )
                            .font(.caption2.weight(.medium))
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)

                        Button {
                            onReset()
                        } label: {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                        .accessibilityLabel(L10n.text("恢复默认"))
                        .help(L10n.text("恢复默认"))
                    }
                }
                .fixedSize()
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
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                ForEach(points) { point in
                    PointMark(
                        x: .value(L10n.text("内屏"), Double(point.builtInBrightness * 100)),
                        y: .value(L10n.text("外屏"), Double(point.externalBrightness))
                    )
                    .symbolSize(point.isEndpoint ? 30 : 50)
                    .foregroundStyle(
                        point.externalBrightness < 0 || point.builtInBrightness < 0
                            ? Color.purple
                            : (point.isEndpoint ? Color.secondary : Color.accentColor)
                    )
                }

                // 当前工作点指示线与高亮散点
                RuleMark(x: .value(L10n.text("当前内屏"), Double(currentBuiltIn * 100)))
                    .foregroundStyle(.orange.opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                PointMark(
                    x: .value(L10n.text("当前内屏"), Double(currentBuiltIn * 100)),
                    y: .value(L10n.text("当前外屏"), Double(currentExternal))
                )
                .symbolSize(130)
                .foregroundStyle(.orange.opacity(0.25))

                PointMark(
                    x: .value(L10n.text("当前内屏"), Double(currentBuiltIn * 100)),
                    y: .value(L10n.text("当前外屏"), Double(currentExternal))
                )
                .symbolSize(52)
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
            .frame(height: 148)
            .padding(10)
            .luxInnerRowSurface(
                fillColor: Color.primary.opacity(0.025),
                strokeColor: Color.primary.opacity(0.07)
            )

            if isListExpanded {
                ScrollView {
                    VStack(spacing: 5) {
                        ForEach(points) { point in
                            HStack(spacing: 8) {
                                Text(String(format: L10n.text("内屏 %3.0f%%"), point.builtInBrightness * 100))
                                    .font(.caption.monospacedDigit())
                                    .frame(minWidth: 82, alignment: .leading)

                                Image(systemName: "arrow.right")
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)

                                Text(L10n.interpolate("外屏 {0}%", point.externalBrightness))
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .foregroundStyle(point.externalBrightness < 0 ? .purple : .primary)

                                Spacer(minLength: 8)

                                if point.isEndpoint {
                                    LuxStatusBadge(L10n.text("端点"), tint: .secondary)
                                } else {
                                    if point.builtInBrightness < 0 || point.externalBrightness < 0 {
                                        LuxStatusBadge(L10n.text("软压暗"), tint: .purple)
                                    }

                                    Button {
                                        onRemovePoint(point.id)
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(.red.opacity(0.85))
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel(L10n.text("删除此校准点"))
                                    .help(L10n.text("删除此校准点"))
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .luxInnerRowSurface()
                        }
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .frame(maxHeight: 132)
            }
        }

        if isEmbeddedInCard {
            content
        } else {
            content
                .padding(LuxDesignMetrics.cardPadding)
                .luxInnerRowSurface()
        }
    }
}
