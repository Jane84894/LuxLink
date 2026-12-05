import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 视图内共享同心圆角与流式排版辅助

extension View {
    /// 为分组卡片内部的子行、横幅与预览框提供自适应明暗的同心圆角语义表面。
    func luxInnerRowSurface(
        fillColor: Color = Color.primary.opacity(0.035),
        strokeColor: Color = Color.primary.opacity(0.08),
        lineWidth: CGFloat = 0.5
    ) -> some View {
        let shape = ConcentricRectangle(
            corners: .concentric(minimum: .fixed(LuxDesignMetrics.innerMinimumRadius)),
            isUniform: true
        )
        return self
            .background(fillColor, in: shape)
            .overlay(shape.stroke(strokeColor, lineWidth: lineWidth))
            .contentShape(shape)
    }
}

/// 自动换行的水平流式布局：避免多语言（如西班牙语）长按钮组或徽标流在窄窗口下裁切。
struct LuxSettingsFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                maxRowWidth = max(maxRowWidth, x - horizontalSpacing)
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
            maxRowWidth = max(maxRowWidth, x - horizontalSpacing)
        }

        return CGSize(width: proposal.width ?? maxRowWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                proposal: ProposedViewSize(size)
            )
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - 1. 同步、底层参数与双屏顶部 OSD 设置

struct SyncParametersSettingsSection: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        let isExtSubZero = engine.unifiedExternalBrightness < 0

        VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
            LuxSectionCard(
                title: L10n.text("工作模式与双屏联动"),
                systemImage: "sun.max.fill",
                iconTint: .orange
            ) {
                Picker(L10n.text("同步模式"), selection: $engine.syncMode) {
                    ForEach(SyncMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(engine.syncMode.shortHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider()
                    .opacity(0.6)

                HStack(spacing: 8) {
                    Text(L10n.text("内置屏当前等效亮度"))
                        .font(.subheadline.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)

                    if engine.virtualSubZeroBuiltIn < 0 {
                        LuxStatusBadge(L10n.text("零下压暗"), tint: .purple)
                    }

                    Spacer(minLength: 8)

                    GlassEffectContainer(spacing: 4) {
                        HStack(spacing: 4) {
                            Button {
                                engine.stepBrightnessDown()
                            } label: {
                                Image(systemName: "minus")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 14, height: 14)
                            }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.small)
                            .accessibilityLabel(L10n.text("到达 0% 后进入零下压暗（快捷键：⌥F1 / ⌃⌥↓）"))
                            .help(L10n.text("到达 0% 后进入零下压暗（快捷键：⌥F1 / ⌃⌥↓）"))

                            Button {
                                engine.stepBrightnessUp()
                            } label: {
                                Image(systemName: "plus")
                                    .font(.caption.weight(.bold))
                                    .frame(width: 14, height: 14)
                            }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.circle)
                            .controlSize(.small)
                            .disabled(engine.virtualSubZeroBuiltIn >= 0 && engine.unifiedExternalBrightness >= 0)
                            .accessibilityLabel(L10n.text("从零下软件压暗逐步恢复（快捷键：⌥F2 / ⌃⌥↑）"))
                            .help(L10n.text("从零下软件压暗逐步恢复（快捷键：⌥F2 / ⌃⌥↑）"))
                        }
                    }

                    Text(String(format: "%.0f%%", engine.effectiveBuiltInBrightness * 100))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(engine.virtualSubZeroBuiltIn < 0 ? .purple : .primary)
                        .frame(minWidth: 48, alignment: .trailing)
                }

                Divider()
                    .opacity(0.6)

                LuxSwitchRow(
                    L10n.text("强制使用软件调光"),
                    subtitle: L10n.text("对所有外接屏使用软件调光。关闭后优先使用 DDC/CI。"),
                    isOn: $engine.forceSoftwareDimming
                )

                LuxSliderRow(
                    title: L10n.text(engine.softwareBrightnessDisplay != nil
                        ? "外接屏软件亮度"
                        : "外接屏目标综合亮度（-85% 软件压暗 ~ 100% 硬件背光）"),
                    valueText: "\(engine.unifiedExternalBrightness)%",
                    value: Binding(
                        get: { Double(engine.unifiedExternalBrightness) },
                        set: { engine.setManualUnifiedBrightness(Int($0.rounded())) }
                    ),
                    range: -85...100,
                    step: 1,
                    tint: isExtSubZero ? .purple : .accentColor,
                    onEditingChanged: { engine.setSliderEditing($0) }
                )

                HStack(spacing: 10) {
                    Text(engine.softwareBrightnessDisplay != nil
                        ? L10n.text("100% 为当前背光亮度")
                        : L10n.interpolate("硬件背光 {0}% · 软件压暗 {1}%", engine.externalBrightness, engine.subZeroDimming))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Button(L10n.text("记录为当前曲线校准点")) {
                        engine.recordCurrentCalibrationPoint()
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                }
            }

            LuxSectionCard(
                title: L10n.text("过渡缓冲与平滑参数"),
                systemImage: "waveform.path.ecg"
            ) {
                LabeledContent(L10n.text("响应速度")) {
                    Picker(L10n.text("响应速度"), selection: $engine.transitionSpeed) {
                        ForEach(TransitionSpeed.allCases) { speed in
                            Text(speed.displayName).tag(speed)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 200, alignment: .trailing)
                }
                .font(.subheadline)

                Divider()
                    .opacity(0.6)

                LabeledContent(L10n.text("缓动曲线")) {
                    Picker(L10n.text("缓动曲线"), selection: $engine.transitionEasing) {
                        ForEach(TransitionEasing.allCases) { easing in
                            Text(easing.displayName).tag(easing)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 200, alignment: .trailing)
                    .disabled(engine.transitionSpeed == .off)
                }
                .font(.subheadline)
            }

            LuxSectionCard(
                title: L10n.text("轮询、DDC 通信与零下步进详细参数"),
                systemImage: "cpu"
            ) {
                LuxSliderRow(
                    title: L10n.text("内置屏亮度轮询间隔"),
                    subtitle: L10n.text("越短跟随 F1/F2 越跟手，默认 150 ms"),
                    valueText: "\(engine.pollingIntervalMs) ms",
                    value: Binding(
                        get: { Double(engine.pollingIntervalMs) },
                        set: { engine.pollingIntervalMs = Int($0.rounded()) }
                    ),
                    range: 100...500,
                    step: 25
                )

                Divider()
                    .opacity(0.6)

                LuxSliderRow(
                    title: L10n.text("DDC/CI I2C 写入节流间隔"),
                    subtitle: L10n.text("串行队列防闪烁最小写周期（安全下限 80 ms）"),
                    valueText: "\(engine.ddcWriteIntervalMs) ms",
                    value: Binding(
                        get: { Double(engine.ddcWriteIntervalMs) },
                        set: { engine.ddcWriteIntervalMs = Int($0.rounded()) }
                    ),
                    range: 80...200,
                    step: 10
                )

                Divider()
                    .opacity(0.6)

                LuxSliderRow(
                    title: L10n.text("零下软件压暗单步步幅"),
                    subtitle: L10n.text("0% 以下每次按降低/升高键（⌥F1/⌥F2、⌃⌥↓/↑）变化的百分比"),
                    valueText: "\(engine.subZeroStepPercent)%",
                    value: Binding(
                        get: { Double(engine.subZeroStepPercent) },
                        set: { engine.subZeroStepPercent = Int($0.rounded()) }
                    ),
                    range: 2...15,
                    step: 1,
                    tint: .purple
                )
            }

            LuxSectionCard(
                title: L10n.text("双屏顶部亮度提示条（OSD）"),
                systemImage: "macwindow.on.rectangle"
            ) {
                LuxSwitchRow(
                    L10n.text("调节亮度时同时在内置屏与外接屏顶部显示亮度提示条"),
                    isOn: $engine.isDualScreenOSDEnabled
                )

                Divider()
                    .opacity(0.6)

                LuxSwitchRow(
                    L10n.text("使用 LuxLink 提示条替代系统亮度提示"),
                    isOn: $engine.suppressSystemOSDWhenActive
                )
                .disabled(!engine.isDualScreenOSDEnabled)

                if engine.isDualScreenOSDEnabled,
                   engine.suppressSystemOSDWhenActive,
                   !engine.isNativeBrightnessKeyInterceptionActive {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.orange)

                        Text(L10n.text(engine.hasNativeBrightnessKeyAccess
                            ? "辅助功能已授权。亮度键拦截暂时无法启用。"
                            : "在 macOS 26 及以上版本，替代亮度键触发的系统提示需要辅助功能权限。授权后返回 LuxLink。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 8)

                        Button(L10n.text(engine.hasNativeBrightnessKeyAccess ? "重试" : "授予辅助功能权限")) {
                            engine.requestNativeBrightnessKeyAccess()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .luxInnerRowSurface(
                        fillColor: Color.orange.opacity(0.10),
                        strokeColor: Color.orange.opacity(0.28),
                        lineWidth: 0.5
                    )
                }

                Divider()
                    .opacity(0.6)

                LuxSliderRow(
                    title: L10n.text("提示条自动隐藏停留时长"),
                    subtitle: L10n.text("停止调节后保留展示的秒数"),
                    valueText: String(format: "%.2f s", engine.osdHideDelaySeconds),
                    value: $engine.osdHideDelaySeconds,
                    range: 0.8...4.0,
                    step: 0.05
                )
                .disabled(!engine.isDualScreenOSDEnabled)

                HStack {
                    Spacer()
                    Button(L10n.text("预览双屏提示条")) {
                        engine.previewDualScreenOSD()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
        }
    }
}

// MARK: - 2. 状态栏组件开关与排序自定义

struct MenuBarLayoutSettingsSection: View {
    @Bindable var engine: SyncEngine
    @State private var targetedComponentID: MenuBarComponentID?

    var body: some View {
        VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
            LuxSectionCard(
                title: L10n.text("状态栏快速布局模板"),
                systemImage: "menubar.rectangle"
            ) {
                GlassEffectContainer(spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(MenuBarLayoutPreset.allCases) { preset in
                            LuxSelectableTile(isSelected: isPresetActive(preset)) {
                                engine.applyMenuBarLayoutPreset(preset)
                            } content: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        Image(systemName: presetIcon(for: preset))
                                            .font(.subheadline.weight(.semibold))
                                            .symbolRenderingMode(.hierarchical)
                                            .foregroundStyle(isPresetActive(preset) ? Color.accentColor : .secondary)

                                        Text(preset.displayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.85)
                                    }

                                    Text(preset.description)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxHeight: .infinity, alignment: .topLeading)
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                    .opacity(0.6)

                LuxSwitchRow(
                    L10n.text("状态栏图标旁同时显示外接亮度数字"),
                    isOn: $engine.menuBarConfiguration.showBrightnessInMenuBarIcon
                )

                Divider()
                    .opacity(0.6)

                LuxSwitchRow(
                    L10n.text("在状态栏底部显示简明操作反馈信息"),
                    isOn: $engine.menuBarConfiguration.showCompactFooterStatus
                )
            }

            LuxSectionCard(
                title: L10n.text("状态栏弹出卡片组件管理与排序"),
                systemImage: "list.bullet.indent"
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("通过开关决定点击菜单栏图标时显示的模块，使用右侧箭头自由调整显示顺序（未勾选的模块仍可在主设置中完整使用）。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.and.down.text.horizontal")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        Text(L10n.text("拖拽调整顺序或使用右侧箭头排序"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                VStack(spacing: 6) {
                    let components = engine.menuBarConfiguration.components
                    ForEach(Array(components.enumerated()), id: \.element.id) { index, item in
                        menuBarComponentRow(
                            item: item,
                            index: index,
                            totalCount: components.count
                        )
                    }
                }

                Divider()
                    .opacity(0.6)

                visibleOrderSummary
            }
        }
    }

    @ViewBuilder
    private func menuBarComponentRow(
        item: MenuBarComponentItem,
        index: Int,
        totalCount: Int
    ) -> some View {
        let isTargeted = targetedComponentID == item.id

        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 14)

            Image(systemName: item.id.systemImage)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(item.isVisible ? Color.accentColor : .secondary)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.id.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(item.isVisible ? .primary : .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(item.id.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            engine.moveMenuBarComponent(item.id, direction: -1)
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                    .disabled(index == 0)
                    .accessibilityLabel(L10n.text("上移"))
                    .help(L10n.text("上移"))

                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            engine.moveMenuBarComponent(item.id, direction: 1)
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                    .disabled(index == totalCount - 1)
                    .accessibilityLabel(L10n.text("下移"))
                    .help(L10n.text("下移"))
                }
            }

            Toggle(
                item.id.title,
                isOn: Binding(
                    get: { item.isVisible },
                    set: { engine.setMenuBarComponent(item.id, visible: $0) }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .luxInnerRowSurface(
            fillColor: isTargeted
                ? Color.accentColor.opacity(0.12)
                : Color.primary.opacity(item.isVisible ? 0.04 : 0.02),
            strokeColor: isTargeted
                ? Color.accentColor.opacity(0.55)
                : Color.primary.opacity(0.08),
            lineWidth: isTargeted ? 1 : 0.5
        )
        .draggable(item.id.rawValue)
        .dropDestination(for: String.self) { droppedIDs, _ in
            guard let raw = droppedIDs.first,
                  let sourceID = MenuBarComponentID(rawValue: raw),
                  sourceID != item.id,
                  let fromIndex = engine.menuBarConfiguration.components.firstIndex(where: { $0.id == sourceID }),
                  let toIndex = engine.menuBarConfiguration.components.firstIndex(where: { $0.id == item.id }) else {
                return false
            }
            withAnimation(.snappy(duration: 0.2)) {
                engine.moveMenuBarComponents(
                    fromOffsets: IndexSet(integer: fromIndex),
                    toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
                )
            }
            return true
        } isTargeted: { isRowTargeted in
            if isRowTargeted {
                targetedComponentID = item.id
            } else if targetedComponentID == item.id {
                targetedComponentID = nil
            }
        }
    }

    private var visibleOrderSummary: some View {
        let visibleItems = engine.menuBarConfiguration.components.filter(\.isVisible)

        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("当前状态栏呈现顺序："))
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            if visibleItems.isEmpty {
                LuxStatusBadge(L10n.text("无启用组件"), tint: .orange, showsDot: true)
            } else {
                LuxSettingsFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(visibleItems) { item in
                        LuxStatusBadge(
                            item.id.title,
                            tint: .accentColor,
                            systemImage: item.id.systemImage
                        )
                    }
                }
            }
        }
    }

    private func isPresetActive(_ preset: MenuBarLayoutPreset) -> Bool {
        let currentVisible = Set(engine.menuBarConfiguration.visibleComponentIDs())
        let presetVisible = Set(MenuBarConfiguration.preset(preset).visibleComponentIDs())
        return currentVisible == presetVisible
    }

    private func presetIcon(for preset: MenuBarLayoutPreset) -> String {
        switch preset {
        case .minimal: return "rectangle.split.1x2"
        case .simplified: return "rectangle.grid.2x2"
        case .full: return "square.grid.3x3.fill"
        }
    }
}

// MARK: - 3. 精准校准锚点管理区

struct CalibrationSettingsSection: View {
    @Bindable var engine: SyncEngine
    @State private var customBuiltInPercent: Int = 50
    @State private var customExternalPercent: Int = 50
    @State private var guidedSelection: DisplayCalibrationSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
            LuxSectionCard(
                title: L10n.text("双屏亮度映射曲线与锚点列表"),
                systemImage: "chart.xyaxis.line"
            ) {
                Button(L10n.text("双屏校准向导")) {
                    if let id = engine.primaryTopologyID, let name = engine.externalBrightnessDisplayName {
                        guidedSelection = DisplayCalibrationSelection(id: id, name: name)
                    }
                }
                .buttonStyle(.glassProminent)
                .disabled(engine.primaryTopologyID.map { !engine.canCalibrateDisplay($0) } ?? true)
                .help(L10n.text("校准需要启用内置屏并使用扩展显示"))
                CalibrationCurveView(
                    points: engine.calibrationStore.points,
                    sampledCurve: engine.calibrationStore.sampledCurvePoints(
                        steps: 80,
                        from: CalibrationPoint.minBuiltIn
                    ),
                    curveMode: engine.calibrationStore.curveMode,
                    currentBuiltIn: engine.effectiveBuiltInBrightness,
                    currentExternal: engine.unifiedExternalBrightness,
                    onChangeCurveMode: { engine.setCalibrationCurveMode($0) },
                    onApplyPreset: { engine.applyCurvePreset($0) },
                    onRemovePoint: { engine.removeCalibrationPoint(id: $0) },
                    onReset: { engine.resetCalibrationToDefault() }
                )
            }

            LuxSectionCard(
                title: L10n.text("精准写入自定义校准锚点（支持 -85% ~ 100%）"),
                systemImage: "plus.viewfinder"
            ) {
                HStack(alignment: .top, spacing: 16) {
                    CalibrationValueColumn(
                        title: L10n.interpolate("内置屏参考亮度：{0}%", customBuiltInPercent),
                        value: $customBuiltInPercent,
                        range: -85...100
                    )

                    CalibrationValueColumn(
                        title: L10n.interpolate("外接屏目标亮度：{0}%", customExternalPercent),
                        value: $customExternalPercent,
                        range: -85...100
                    )
                }

                GlassEffectContainer(spacing: 8) {
                    LuxSettingsFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        Button(L10n.text("按上方数值写入锚点")) {
                            engine.addCustomCalibrationPoint(
                                builtInPercent: customBuiltInPercent,
                                externalPercent: customExternalPercent
                            )
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)

                        Button(L10n.text("按当前实时双屏亮度记录")) {
                            engine.recordCurrentCalibrationPoint()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
            }
        }
        .sheet(item: $guidedSelection) { selection in
            GuidedCalibrationView(engine: engine, selection: selection)
        }
    }
}

private struct CalibrationValueColumn: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        let tint: Color = value < 0 ? .purple : .accentColor

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(value < 0 ? .purple : .primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                Stepper(title, value: $value, in: range, step: 5)
                    .labelsHidden()
                    .controlSize(.small)
            }

            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { value = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            )
            .tint(tint)
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue("\(value)%")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - 4. 配置保存、导入导出、硬件诊断与系统集成

struct ConfigAndSystemSettingsSection: View {
    private static let sampleCLICommand = "luxlink status"

    @Bindable var engine: SyncEngine
    @Binding var language: AppLanguage
    @State private var showResetConfirmation = false
    @State private var importExportFeedback: String?
    @State private var copiedCLICommand = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
            LuxSectionCard(title: L10n.text("语言"), systemImage: "globe") {
                LabeledContent(L10n.text("界面语言")) {
                    Picker(L10n.text("界面语言"), selection: $language) {
                        ForEach(AppLanguage.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: 200, alignment: .trailing)
                }
                .font(.subheadline)
            }

            LuxSectionCard(
                title: L10n.text("保存、备份与导入配置文件"),
                systemImage: "externaldrive.badge.checkmark"
            ) {
                GlassEffectContainer(spacing: 8) {
                    LuxSettingsFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        Button {
                            engine.saveAllConfiguration()
                            importExportFeedback = L10n.interpolate(
                                "已将当前全部设置、{0} 个校准锚点与 {1} 个预设保存到本地存储。",
                                engine.calibrationStore.points.count,
                                engine.presetStore.presets.count
                            )
                        } label: {
                            Label(L10n.text("立即保存全部配置"), systemImage: "checkmark.circle.fill")
                        }
                        .buttonStyle(.glassProminent)

                        Button {
                            exportConfigFile()
                        } label: {
                            Label(L10n.text("导出配置文件 (.json)..."), systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.glass)

                        Button {
                            importConfigFile()
                        } label: {
                            Label(L10n.text("从文件导入配置..."), systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.glass)

                        Button(role: .destructive) {
                            showResetConfirmation = true
                        } label: {
                            Label(L10n.text("恢复默认设置"), systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.glass)
                        .tint(.red)
                    }
                }

                if let savedDate = engine.lastSavedConfigDate {
                    let time = savedDate.formatted(
                        .dateTime.year().month().day().hour().minute().second().locale(L10n.currentLanguage.locale)
                    )
                    Text(L10n.interpolate("最近一次显式保存：{0}", time))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let importExportFeedback {
                    Text(importExportFeedback)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .alert(L10n.text("确认恢复全部默认设置？"), isPresented: $showResetConfirmation) {
                Button(L10n.text("取消"), role: .cancel) {}
                Button(L10n.text("恢复默认"), role: .destructive) {
                    engine.resetAllSettingsToDefaults()
                    importExportFeedback = L10n.text("已重置为默认配置。")
                }
            } message: {
                Text(L10n.text("将清空自定义校准曲线、自定义场景预设、状态栏布局与高级参数，恢复为出厂默认值（建议先导出 .json 备份）。"))
            }

            LuxSectionCard(
                title: L10n.text("系统启动、快捷键与硬件状态诊断"),
                systemImage: "stethoscope"
            ) {
                LuxSwitchRow(
                    L10n.text("登录 macOS 时自动启动 LuxLink（无 Dock 常驻）"),
                    isOn: Binding(
                        get: { engine.isLaunchAtLoginEnabled },
                        set: { engine.setLaunchAtLogin($0) }
                    )
                )

                Divider()
                    .opacity(0.6)

                VStack(alignment: .leading, spacing: 6) {
                    if let display = engine.connectedDisplay {
                        LabeledContent(L10n.text("已识别外接显示器"), value: display.displayName)
                        LabeledContent(
                            L10n.text("接口通道"),
                            value: display.isHDMIConverter ? L10n.text("原生 HDMI (0xB7)") : "DP / USB-C (0x37)"
                        )
                        LabeledContent(
                            L10n.text("双向 DDC/CI 读取"),
                            value: display.supportsDDCRead ? L10n.text("支持") : L10n.text("仅写入模式")
                        )
                        LabeledContent(
                            L10n.text("支持的控制指令"),
                            value: supportedFeaturesSummary(for: display)
                        )
                    } else if let display = engine.softwareBrightnessDisplay {
                        LabeledContent(L10n.text("已识别外接显示器"), value: display.name)
                        LabeledContent(L10n.text("当前状态"), value: L10n.text("软件调光"))
                        Text(L10n.text("100% 为当前背光亮度"))
                            .foregroundStyle(.secondary)
                    } else {
                        LabeledContent(L10n.text("当前状态")) {
                            LuxStatusBadge(
                                L10n.text("未检测到外接显示器"),
                                tint: .orange,
                                showsDot: true
                            )
                        }
                        Text(L10n.text("当前未检测到外接显示器 DDC/CI 通道"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let lastSync = engine.lastSyncDate, let lastValue = engine.lastSyncedBrightness {
                        LabeledContent(
                            L10n.text("最近成功 DDC 写入"),
                            value: "\(lastValue)% · \(lastSync.formatted(date: .omitted, time: .standard))"
                        )
                    }
                }
                .font(.caption)

                Divider()
                    .opacity(0.6)

                DisplayDiagnosticCopyButton()

                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("零权限快捷键 & 命令行 CLI（无需辅助功能权限）"))
                        .font(.caption.weight(.semibold))

                    Text(L10n.text("• 0% 以下进入/退出软件压暗：⌥F1 / ⌥F2 或 ⌃⌥↓ / ⌃⌥↑（在 0% 时直接连按 F1 也可触发）"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(L10n.text("• 命令行终端控制：luxlink status | luxlink set brightness 55 | luxlink step down | luxlink settings | luxlink save"))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 10) {
                        Text(Self.sampleCLICommand)
                            .font(.caption.monospaced())
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)

                        Spacer(minLength: 8)

                        Button {
                            copyCLICommand()
                        } label: {
                            Label(
                                copiedCLICommand ? L10n.text("已复制") : L10n.text("复制命令"),
                                systemImage: copiedCLICommand ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .luxInnerRowSurface()
                }
            }
        }
    }

    private func copyCLICommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.sampleCLICommand, forType: .string)
        copyResetTask?.cancel()
        withAnimation(.snappy(duration: 0.2)) {
            copiedCLICommand = true
        }
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.2)) {
                copiedCLICommand = false
            }
        }
    }

    private func supportedFeaturesSummary(for info: ExternalDisplayInfo) -> String {
        var tags = [L10n.text("亮度(0x10)")]
        if info.supportsContrast { tags.append(L10n.text("对比度(0x12)")) }
        if info.supportsVolume { tags.append(L10n.text("音量(0x62)")) }
        if info.supportsInputSource { tags.append(L10n.text("输入源(0x60)")) }
        if info.supportsColorGain { tags.append(L10n.text("RGB增益")) }
        return tags.joined(separator: " / ")
    }

    private func exportConfigFile() {
        let panel = NSSavePanel()
        panel.title = L10n.text("导出 LuxLink 完整配置文件")
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "LuxLink-Config.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try engine.exportConfigJSON()
                try data.write(to: url, options: .atomic)
                importExportFeedback = L10n.interpolate("已成功导出到：{0}", url.lastPathComponent)
            } catch {
                importExportFeedback = L10n.interpolate("导出失败：{0}", error.localizedDescription)
            }
        }
    }

    private func importConfigFile() {
        let panel = NSOpenPanel()
        panel.title = L10n.text("导入 LuxLink 配置文件")
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try Data(contentsOf: url)
                try engine.importConfigJSON(data)
                importExportFeedback = L10n.interpolate("已成功导入并应用：{0}", url.lastPathComponent)
            } catch {
                importExportFeedback = L10n.interpolate("导入失败（文件格式不匹配）：{0}", error.localizedDescription)
            }
        }
    }
}
