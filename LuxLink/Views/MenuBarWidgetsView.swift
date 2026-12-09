import AppKit
import Charts
import SwiftUI

/// 根据组件 ID 渲染对应的轻量控制模块（由状态栏自定义配置驱动显隐与顺序）
struct MenuBarWidgetRenderer: View {
    let componentID: MenuBarComponentID
    @Bindable var engine: SyncEngine
    var usesCardContainer: Bool = true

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
            ContrastWidget(engine: engine, usesCardContainer: usesCardContainer)
        case .volume:
            VolumeWidget(engine: engine, usesCardContainer: usesCardContainer)
        case .nightMode:
            NightModeWidget(engine: engine)
        case .presets:
            PresetsCompactWidget(engine: engine)
        case .inputSource:
            InputSourceCompactWidget(engine: engine)
        case .miniCurve:
            MiniCurveWidget(engine: engine)
        case .wledColorTemperature:
            WLEDColorWidget(control: engine.wledDisplayPower)
        }
    }
}

struct WLEDColorWidget: View {
    let control: WLEDDisplayPower

    var body: some View {
        LuxSectionCard(title: L10n.text("WLED 色温滑块"), systemImage: "lightbulb.led") {
            VStack(alignment: .leading, spacing: 6) {
                if !control.addressIsValid {
                    hint("请先在「屏幕与昼夜定时」填写 WLED 地址。")
                } else if let value = control.colorValue {
                    HStack {
                        Text(L10n.text("暖白")).font(.caption)
                        Slider(value: Binding(
                            get: { Double(control.colorValue ?? value) },
                            set: { control.setColor(Int($0.rounded())) }
                        ), in: 0...255, step: 1)
                        .accessibilityLabel(L10n.text("WLED 色温滑块"))
                        .disabled(control.colorStatus == .loading)
                        Text(L10n.text("冷白")).font(.caption)
                        refreshButton
                    }
                    if control.mixedColor { hint("灯带色温不同，拖动会将支持调色温的灯带统一。") }
                    if control.colorStatus == .failed { hint("未能同步 WLED，请重试。") }
                } else {
                    HStack {
                        if control.colorStatus == .unsupported {
                            hint("这台 WLED 没有可调色温的灯带。")
                        } else if control.colorStatus == .loading {
                            hint("正在读取 WLED 色温…")
                        } else {
                            hint("未能同步 WLED，请重试。")
                        }
                        Spacer()
                        refreshButton
                    }
                }
            }
        }
        .task(id: control.address) { await control.refreshColor() }
    }

    private func hint(_ text: String) -> some View {
        Text(L10n.text(text)).font(.caption).foregroundStyle(.secondary)
    }

    private var refreshButton: some View {
        Button {
            Task { await control.refreshColor() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(L10n.text("刷新 WLED 色温"))
        .help(L10n.text("刷新 WLED 色温"))
        .disabled(control.colorStatus == .loading || control.colorStatus == .writing)
    }
}

// MARK: - 共享紧凑控件与流式布局辅助

private struct WidgetHeaderLabel: View {
    let title: String
    let systemImage: String
    var iconTint: Color = .secondary

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(iconTint)

            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }
}

private struct LuxCapsuleProgressViewStyle: ProgressViewStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        let fraction = min(max(configuration.fractionCompleted ?? 0, 0), 1)
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))

                Capsule()
                    .fill(tint)
                    .frame(width: max(fraction > 0 ? 6 : 0, proxy.size.width * fraction))
                    .animation(.easeOut(duration: 0.16), value: fraction)
            }
        }
        .frame(height: 6)
        .clipShape(Capsule())
    }
}

private struct LuxFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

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

        let resolvedWidth = proposal.width ?? maxRowWidth
        return CGSize(width: resolvedWidth, height: y + rowHeight)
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

private struct QuickActionTile: View {
    let title: String
    let systemImage: String
    var tint: Color? = nil
    var iconTint: Color = .primary
    var isActive: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isDisabled ? .secondary : iconTint)
                    .frame(height: 18)

                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(isDisabled ? .secondary : .primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.82)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .opacity(isDisabled ? 0.55 : 1.0)
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .glassEffect(
            .regular.tint(tint).interactive(!isDisabled),
            in: .rect(cornerRadius: 13, style: .continuous)
        )
        .disabled(isDisabled)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - 10 个 Control Center 风格状态栏可配置微件

private struct ModePickerWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        let pickerControlSize = preferredSegmentedControlSize

        LuxPopoverCard {
            Picker(L10n.text("同步模式"), selection: $engine.syncMode) {
                ForEach(SyncMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(pickerControlSize)

            HStack(alignment: .center, spacing: 6) {
                Text(engine.syncMode.shortHint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                if engine.transitionSpeed != .off {
                    LuxStatusBadge(engine.transitionSpeed.displayName, tint: .secondary)
                        .fixedSize()
                }
            }
        }
    }

    private var preferredSegmentedControlSize: ControlSize {
        let labels = SyncMode.allCases.map(\.displayName)
        let availableWidth = LuxDesignMetrics.popoverWidth - 28 - (LuxDesignMetrics.popoverCardPadding * 2)
        let candidates: [(ControlSize, NSControl.ControlSize)] = [
            (.regular, .regular),
            (.small, .small),
            (.mini, .mini)
        ]

        for (swiftUISize, nsSize) in candidates {
            let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: nsSize))
            let widths = labels.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }
            let maxWidth = widths.max() ?? 0
            let totalWidth = widths.reduce(0, +) + CGFloat(labels.count) * 22
            if maxWidth <= 104 && totalWidth <= availableWidth {
                return swiftUISize
            }
        }
        return .mini
    }
}

private struct BuiltInBrightnessWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        let isSubZero = engine.virtualSubZeroBuiltIn < 0

        LuxPopoverCard {
            if isSubZero {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        titleLabel(isSubZero: true)
                            .fixedSize()
                        LuxStatusBadge(L10n.text("零下压暗"), tint: .purple)
                            .fixedSize()
                        Spacer(minLength: 4)
                        stepAndValueCluster(isSubZero: true)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            titleLabel(isSubZero: true)
                            Spacer(minLength: 4)
                            stepAndValueCluster(isSubZero: true)
                        }
                        LuxStatusBadge(L10n.text("零下压暗"), tint: .purple)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    titleLabel(isSubZero: false)
                    Spacer(minLength: 4)
                    stepAndValueCluster(isSubZero: false)
                }
            }

            if isSubZero {
                ProgressView(value: Double(-engine.virtualSubZeroBuiltIn), total: 0.85)
                    .progressViewStyle(LuxCapsuleProgressViewStyle(tint: .purple))
                    .tint(.purple)
            } else {
                ProgressView(value: Double(engine.builtInBrightness), total: 1.0)
                    .progressViewStyle(LuxCapsuleProgressViewStyle(tint: .secondary))
                    .tint(.secondary)
            }
        }
    }

    private func titleLabel(isSubZero: Bool) -> some View {
        WidgetHeaderLabel(
            title: L10n.text("内置屏幕"),
            systemImage: "laptopcomputer",
            iconTint: isSubZero ? .purple : .secondary
        )
    }

    private func stepAndValueCluster(isSubZero: Bool) -> some View {
        HStack(spacing: 6) {
            GlassEffectContainer(spacing: 4) {
                HStack(spacing: 4) {
                    Button {
                        engine.stepBrightnessDown()
                    } label: {
                        Image(systemName: "minus")
                            .font(.caption2.weight(.bold))
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.mini)
                    .accessibilityLabel(L10n.text("到达 0% 后进入零下压暗（快捷键：⌥F1 / ⌃⌥↓）"))
                    .help(L10n.text("到达 0% 后进入零下压暗（快捷键：⌥F1 / ⌃⌥↓）"))

                    Button {
                        engine.stepBrightnessUp()
                    } label: {
                        Image(systemName: "plus")
                            .font(.caption2.weight(.bold))
                            .frame(width: 12, height: 12)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.mini)
                    .disabled(engine.virtualSubZeroBuiltIn >= 0 && engine.unifiedExternalBrightness >= 0)
                    .accessibilityLabel(L10n.text("从零下软件压暗逐步恢复（快捷键：⌥F2 / ⌃⌥↑）"))
                    .help(L10n.text("从零下软件压暗逐步恢复（快捷键：⌥F2 / ⌃⌥↑）"))
                }
            }

            Text(String(format: "%.0f%%", engine.effectiveBuiltInBrightness * 100))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(isSubZero ? .purple : .secondary)
                .lineLimit(1)
                .frame(minWidth: 40, alignment: .trailing)
        }
        .fixedSize()
    }
}

private struct ExternalBrightnessWidget: View {
    @Bindable var engine: SyncEngine
    @Namespace private var glassNamespace

    var body: some View {
        let isSubZero = engine.unifiedExternalBrightness < 0
        let showsRestore = engine.hasManualPreviewAdjustment && engine.syncMode != .manual

        LuxPopoverCard {
            HStack(spacing: 6) {
                WidgetHeaderLabel(
                    title: engine.externalBrightnessDisplayName ?? L10n.text("外接屏幕"),
                    systemImage: isSubZero ? "moon.zzz.fill" : "sun.max.fill",
                    iconTint: isSubZero ? .purple : .accentColor
                )

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    if engine.isDraggingExternalSlider || engine.hasManualPreviewAdjustment {
                        LuxStatusBadge(L10n.text("微调中"), tint: .orange)
                    }

                    Text("\(engine.unifiedExternalBrightness)%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(isSubZero ? .purple : .primary)
                        .lineLimit(1)
                        .frame(minWidth: 40, alignment: .trailing)
                }
                .fixedSize()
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
            .tint(isSubZero ? .purple : .accentColor)
            .controlSize(.small)
            .disabled(!engine.canAdjustExternalBrightness && engine.unifiedExternalBrightness >= 0)
            .accessibilityLabel(engine.externalBrightnessDisplayName ?? L10n.text("外接屏幕"))

            HStack(spacing: 6) {
                Text(engine.softwareBrightnessDisplay != nil
                    ? L10n.text("100% 为当前背光亮度")
                    : L10n.interpolate("硬件 {0}% · 压暗 {1}%", engine.externalBrightness, engine.subZeroDimming))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button(L10n.text("校准点 +")) {
                            engine.recordCurrentCalibrationPoint()
                        }
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .buttonStyle(.glassProminent)
                        .controlSize(.mini)
                        .glassEffectID("recordCalibrationPoint", in: glassNamespace)

                        if showsRestore {
                            Button(L10n.text("恢复")) {
                                engine.resumeAutoSyncFromPreview()
                            }
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                            .glassEffectID("restoreAutoSync", in: glassNamespace)
                            .glassEffectTransition(.matchedGeometry)
                        }
                    }
                    .animation(.snappy(duration: 0.22), value: showsRestore)
                }
                .fixedSize()
            }
        }
    }
}

private struct QuickActionsWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        let isFacelight = engine.isFacelightActive
        let isExternalBlackOut = engine.activeBlackOutMode == .externalOnly
        let isCleaningBlackOut = engine.activeBlackOutMode == .cleaningAll

        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                QuickActionTile(
                    title: isFacelight ? L10n.text("关补光") : L10n.text("补光灯"),
                    systemImage: isFacelight ? "flashlight.on.fill" : "flashlight.off.fill",
                    tint: isFacelight ? .yellow.opacity(0.38) : nil,
                    iconTint: isFacelight ? .orange : .primary,
                    isActive: isFacelight
                ) {
                    engine.toggleFacelight()
                }

                QuickActionTile(
                    title: L10n.text("外接息屏"),
                    systemImage: "rectangle.on.rectangle.slash",
                    tint: isExternalBlackOut ? Color.accentColor.opacity(0.28) : nil,
                    iconTint: isExternalBlackOut ? .accentColor : .primary,
                    isActive: isExternalBlackOut,
                    isDisabled: !engine.topologyItems.contains(where: { !$0.isBuiltIn })
                ) {
                    engine.setBlackOutMode(.externalOnly)
                }

                QuickActionTile(
                    title: L10n.text("清洁黑屏"),
                    systemImage: "sparkles",
                    tint: isCleaningBlackOut ? Color.accentColor.opacity(0.28) : nil,
                    iconTint: isCleaningBlackOut ? .accentColor : .primary,
                    isActive: isCleaningBlackOut
                ) {
                    engine.setBlackOutMode(.cleaningAll)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ContrastWidget: View {
    @Bindable var engine: SyncEngine
    var usesCardContainer: Bool = true

    var body: some View {
        if usesCardContainer {
            LuxPopoverCard {
                content
            }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                WidgetHeaderLabel(
                    title: L10n.text("对比度"),
                    systemImage: "circle.lefthalf.filled",
                    iconTint: .secondary
                )

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Toggle(isOn: $engine.linkContrastToBrightness) {
                        Text(L10n.text("联动"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    Text("\(engine.externalContrast)%")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(engine.connectedDisplay == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .frame(minWidth: 36, alignment: .trailing)
                }
                .fixedSize()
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
            .accessibilityLabel(L10n.text("对比度"))
        }
    }
}

private struct VolumeWidget: View {
    @Bindable var engine: SyncEngine
    var usesCardContainer: Bool = true

    var body: some View {
        if usesCardContainer {
            LuxPopoverCard {
                content
            }
        } else {
            content
        }
    }

    private var content: some View {
        let isSupported = engine.connectedDisplay?.supportsVolume == true
        let iconName = engine.externalVolume == 0 ? "speaker.slash" : "speaker.wave.2"

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                WidgetHeaderLabel(
                    title: L10n.text("显示器音量"),
                    systemImage: iconName,
                    iconTint: engine.externalVolume == 0 ? .secondary : .accentColor
                )

                Spacer(minLength: 4)

                Text("\(engine.externalVolume)%")
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isSupported ? .primary : .secondary)
                    .lineLimit(1)
                    .frame(minWidth: 36, alignment: .trailing)
                    .fixedSize()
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
            .disabled(!isSupported)
            .accessibilityLabel(L10n.text("显示器音量"))
        }
    }
}

private struct NightModeWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        LuxPopoverCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    WidgetHeaderLabel(
                        title: L10n.text("夜间护眼暖色"),
                        systemImage: "eye",
                        iconTint: engine.isNightModeEnabled ? .orange : .secondary
                    )

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        Text("\(engine.nightModeWarmth)%")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(engine.isNightModeEnabled ? .orange : .secondary)
                            .lineLimit(1)
                            .frame(minWidth: 36, alignment: .trailing)

                        Toggle(L10n.text("夜间护眼暖色"), isOn: $engine.isNightModeEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    .fixedSize()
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
                    .tint(.orange)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.text("暖色强度"))
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .animation(.snappy(duration: 0.22), value: engine.isNightModeEnabled)
        }
    }
}

private struct PresetsCompactWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        LuxPopoverCard {
            WidgetHeaderLabel(
                title: L10n.text("场景预设"),
                systemImage: "wand.and.stars",
                iconTint: .accentColor
            )

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(engine.presetStore.presets) { preset in
                            Button(preset.displayName) {
                                engine.applyPreset(preset)
                            }
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .buttonStyle(.glass)
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .scrollEdgeEffectStyle(.soft, for: [.leading, .trailing])
        }
    }
}

private struct InputSourceCompactWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        LuxPopoverCard {
            HStack(spacing: 6) {
                WidgetHeaderLabel(
                    title: L10n.text("输入源"),
                    systemImage: "cable.connector",
                    iconTint: .secondary
                )

                Spacer(minLength: 4)

                Text(InputSourceOption.label(for: engine.externalInputSource))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(engine.connectedDisplay == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Button {
                engine.toggleInternalOnly()
            } label: {
                Label(
                    engine.hasSuspendedDesktopDisplays ? L10n.text("恢复外接屏") : L10n.text("仅使用内置屏"),
                    systemImage: engine.hasSuspendedDesktopDisplays ? "display.2" : "laptopcomputer"
                )
            }
            .font(.caption)
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(!engine.canToggleInternalOnly)

            if engine.inputSourceVisibility.visibleOptions.isEmpty {
                Text(L10n.text("已隐藏全部输入源快捷按钮"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                GlassEffectContainer(spacing: 6) {
                    LuxFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(engine.inputSourceVisibility.visibleOptions) { option in
                            let isSelected = engine.externalInputSource == Int(option.rawValue)
                            inputPill(for: option, isSelected: isSelected)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func inputPill(for option: InputSourceOption, isSelected: Bool) -> some View {
        let base = Button(option.displayName) {
            engine.switchInputSource(option)
        }
        .font(.caption2.weight(.medium))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .controlSize(.small)
        .disabled(engine.connectedDisplay == nil)

        if isSelected {
            base
                .buttonStyle(.glassProminent)
                .accessibilityAddTraits(.isSelected)
        } else {
            base
                .buttonStyle(.glass)
        }
    }
}

private struct MiniCurveWidget: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        let samples = engine.calibrationStore.sampledCurvePoints(steps: 44, from: CalibrationPoint.minBuiltIn)
        let summaryText = L10n.interpolate(
            "{0} · {1}点",
            engine.calibrationStore.curveMode.displayName,
            engine.calibrationStore.points.count
        )
        let currentX = Double(engine.effectiveBuiltInBrightness * 100)
        let currentY = Double(engine.unifiedExternalBrightness)
        let chartShape = ConcentricRectangle(
            corners: .concentric(minimum: .fixed(LuxDesignMetrics.innerMinimumRadius)),
            isUniform: true
        )

        LuxPopoverCard {
            HStack(spacing: 6) {
                WidgetHeaderLabel(
                    title: L10n.text("映射曲线"),
                    systemImage: "chart.xyaxis.line",
                    iconTint: .accentColor
                )

                Spacer(minLength: 4)

                Text(summaryText)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Chart {
                RuleMark(x: .value(L10n.text("零点"), 0))
                    .foregroundStyle(.secondary.opacity(0.35))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))

                RuleMark(y: .value(L10n.text("零点"), 0))
                    .foregroundStyle(.purple.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))

                ForEach(samples) { pt in
                    AreaMark(
                        x: .value(L10n.text("内屏"), pt.x),
                        yStart: .value(L10n.text("零基准"), 0),
                        yEnd: .value(L10n.text("外屏"), pt.y),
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
                        x: .value(L10n.text("内屏"), pt.x),
                        y: .value(L10n.text("外屏"), pt.y),
                        series: .value(L10n.text("序列"), L10n.text("曲线"))
                    )
                    .foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }

                PointMark(
                    x: .value(L10n.text("当前内屏"), currentX),
                    y: .value(L10n.text("当前外屏"), currentY)
                )
                .foregroundStyle(.orange.opacity(0.28))
                .symbolSize(130)

                PointMark(
                    x: .value(L10n.text("当前内屏"), currentX),
                    y: .value(L10n.text("当前外屏"), currentY)
                )
                .foregroundStyle(.orange)
                .symbolSize(44)
            }
            .chartXScale(domain: -85...100)
            .chartYScale(domain: -85...100)
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .frame(height: 72)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.03), in: chartShape)
            .overlay(
                chartShape.stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("映射曲线预览图"))
            .accessibilityValue(summaryText)
        }
    }
}
