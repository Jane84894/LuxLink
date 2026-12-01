import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. 同步、底层参数与双屏顶部 OSD 设置

struct SyncParametersSettingsSection: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.text("工作模式与双屏联动"), systemImage: "sun.max.fill") {
                Picker(L10n.text("同步模式"), selection: $engine.syncMode) {
                    ForEach(SyncMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text(engine.syncMode.shortHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Divider()

                HStack {
                    Text(L10n.text("内置屏当前等效亮度"))
                        .font(.subheadline)
                    Spacer()
                    Button {
                        engine.stepBrightnessDown()
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button {
                        engine.stepBrightnessUp()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(engine.virtualSubZeroBuiltIn >= 0 && engine.unifiedExternalBrightness >= 0)

                    Text(String(format: "%.0f%%", engine.effectiveBuiltInBrightness * 100))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(engine.virtualSubZeroBuiltIn < 0 ? .purple : .primary)
                        .frame(width: 48, alignment: .trailing)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.text("外接屏目标综合亮度（-85% 软件压暗 ~ 100% 硬件背光）"))
                            .font(.subheadline)
                        Spacer()
                        Text("\(engine.unifiedExternalBrightness)%")
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(engine.unifiedExternalBrightness < 0 ? .purple : .primary)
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

                    HStack {
                        Text(L10n.interpolate("硬件背光 {0}% · 软件压暗 {1}%", engine.externalBrightness, engine.subZeroDimming))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("记录为当前曲线校准点")) {
                            engine.recordCurrentCalibrationPoint()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            SettingsCard(title: L10n.text("过渡缓冲与平滑参数"), systemImage: "waveform.path.ecg") {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("响应速度"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(L10n.text("响应速度"), selection: $engine.transitionSpeed) {
                            ForEach(TransitionSpeed.allCases) { speed in
                                Text(speed.displayName).tag(speed)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("缓动曲线"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker(L10n.text("缓动曲线"), selection: $engine.transitionEasing) {
                            ForEach(TransitionEasing.allCases) { easing in
                                Text(easing.displayName).tag(easing)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .disabled(engine.transitionSpeed == .off)
                    }

                    Spacer()
                }
            }

            SettingsCard(title: L10n.text("轮询、DDC 通信与零下步进详细参数"), systemImage: "cpu") {
                ParameterSliderRow(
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

                ParameterSliderRow(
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

                ParameterSliderRow(
                    title: L10n.text("零下软件压暗单步步幅"),
                    subtitle: L10n.text("0% 以下每次按降低/升高键（⌥F1/⌥F2、⌃⌥↓/↑）变化的百分比"),
                    valueText: "\(engine.subZeroStepPercent)%",
                    value: Binding(
                        get: { Double(engine.subZeroStepPercent) },
                        set: { engine.subZeroStepPercent = Int($0.rounded()) }
                    ),
                    range: 2...15,
                    step: 1
                )
            }

            SettingsCard(title: L10n.text("双屏顶部亮度提示条（OSD）"), systemImage: "macwindow.on.rectangle") {
                Toggle(L10n.text("调节亮度时同时在内置屏与外接屏顶部显示亮度提示条"), isOn: $engine.isDualScreenOSDEnabled)
                    .toggleStyle(.switch)

                Toggle(L10n.text("使用 LuxLink 提示条替代系统亮度提示"), isOn: $engine.suppressSystemOSDWhenActive)
                    .toggleStyle(.switch)
                    .disabled(!engine.isDualScreenOSDEnabled)

                if #available(macOS 26, *),
                   engine.isDualScreenOSDEnabled,
                   engine.suppressSystemOSDWhenActive,
                   !engine.isNativeBrightnessKeyInterceptionActive {
                    Text(L10n.text("在 macOS 26 及以上版本，替代亮度键触发的系统提示需要辅助功能权限。授权后返回 LuxLink。"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Button(L10n.text("授予辅助功能权限")) {
                        engine.requestNativeBrightnessKeyAccess()
                    }
                    .controlSize(.small)
                }

                ParameterSliderRow(
                    title: L10n.text("提示条自动隐藏停留时长"),
                    subtitle: L10n.text("停止调节后保留展示的秒数"),
                    valueText: String(format: "%.2f s", engine.osdHideDelaySeconds),
                    value: $engine.osdHideDelaySeconds,
                    range: 0.8...4.0,
                    step: 0.05
                )
                .disabled(!engine.isDualScreenOSDEnabled)

                Button(L10n.text("预览双屏提示条")) {
                    engine.previewDualScreenOSD()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }
}

// MARK: - 2. 状态栏组件开关与排序自定义

struct MenuBarLayoutSettingsSection: View {
    @Bindable var engine: SyncEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.text("状态栏快速布局模板"), systemImage: "menubar.rectangle") {
                HStack(spacing: 8) {
                    ForEach(MenuBarLayoutPreset.allCases) { preset in
                        Button {
                            engine.applyMenuBarLayoutPreset(preset)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(preset.displayName)
                                    .font(.subheadline.weight(.semibold))
                                Text(preset.description)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Divider()

                Toggle(L10n.text("状态栏图标旁同时显示外接亮度数字"), isOn: $engine.menuBarConfiguration.showBrightnessInMenuBarIcon)
                Toggle(L10n.text("在状态栏底部显示简明操作反馈信息"), isOn: $engine.menuBarConfiguration.showCompactFooterStatus)
            }

            SettingsCard(title: L10n.text("状态栏弹出卡片组件管理与排序"), systemImage: "list.bullet.indent") {
                Text(L10n.text("通过开关决定点击菜单栏图标时显示的模块，使用右侧箭头自由调整显示顺序（未勾选的模块仍可在主设置中完整使用）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(spacing: 6) {
                    ForEach(Array(engine.menuBarConfiguration.components.enumerated()), id: \.element.id) { index, item in
                        HStack(spacing: 10) {
                            Image(systemName: item.id.systemImage)
                                .foregroundStyle(item.isVisible ? Color.accentColor : .secondary)
                                .frame(width: 20)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.id.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(item.isVisible ? .primary : .secondary)
                                Text(item.id.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            HStack(spacing: 4) {
                                Button {
                                    engine.moveMenuBarComponent(item.id, direction: -1)
                                } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.caption2)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(index == 0)

                                Button {
                                    engine.moveMenuBarComponent(item.id, direction: 1)
                                } label: {
                                    Image(systemName: "chevron.down")
                                        .font(.caption2)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .disabled(index == engine.menuBarConfiguration.components.count - 1)
                            }

                            Toggle(
                                "",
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
                        .padding(.vertical, 7)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
                    }
                }

                let visibleTitles = engine.menuBarConfiguration.components.filter(\.isVisible).map(\.id.title)
                HStack(spacing: 6) {
                    Text(L10n.text("当前状态栏呈现顺序："))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(visibleTitles.isEmpty ? L10n.text("无启用组件") : visibleTitles.joined(separator: "  →  "))
                        .font(.caption)
                        .foregroundStyle(visibleTitles.isEmpty ? .orange : .primary)
                }
                .padding(.top, 2)
            }
        }
    }
}

// MARK: - 3. 精准校准锚点管理区

struct CalibrationSettingsSection: View {
    @Bindable var engine: SyncEngine
    @State private var customBuiltInPercent: Int = 50
    @State private var customExternalPercent: Int = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.text("双屏亮度映射曲线与锚点列表"), systemImage: "chart.xyaxis.line") {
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

            SettingsCard(title: L10n.text("精准写入自定义校准锚点（支持 -85% ~ 100%）"), systemImage: "plus.viewfinder") {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.interpolate("内置屏参考亮度：{0}%", customBuiltInPercent))
                            .font(.caption.monospacedDigit())
                        Stepper(value: $customBuiltInPercent, in: -85...100, step: 5) {
                            Slider(
                                value: Binding(
                                    get: { Double(customBuiltInPercent) },
                                    set: { customBuiltInPercent = Int($0.rounded()) }
                                ),
                                in: -85...100,
                                step: 1
                            )
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.interpolate("外接屏目标亮度：{0}%", customExternalPercent))
                            .font(.caption.monospacedDigit())
                        Stepper(value: $customExternalPercent, in: -85...100, step: 5) {
                            Slider(
                                value: Binding(
                                    get: { Double(customExternalPercent) },
                                    set: { customExternalPercent = Int($0.rounded()) }
                                ),
                                in: -85...100,
                                step: 1
                            )
                        }
                    }
                }

                HStack {
                    Button(L10n.text("按上方数值写入锚点")) {
                        engine.addCustomCalibrationPoint(
                            builtInPercent: customBuiltInPercent,
                            externalPercent: customExternalPercent
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button(L10n.text("按当前实时双屏亮度记录")) {
                        engine.recordCurrentCalibrationPoint()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()
                }
            }
        }
    }
}

// MARK: - 4. 配置保存、导入导出、硬件诊断与系统集成

struct ConfigAndSystemSettingsSection: View {
    @Bindable var engine: SyncEngine
    @Binding var language: AppLanguage
    @State private var showResetConfirmation = false
    @State private var importExportFeedback: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SettingsCard(title: L10n.text("语言"), systemImage: "globe") {
                Picker(L10n.text("界面语言"), selection: $language) {
                    ForEach(AppLanguage.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.menu)
            }

            SettingsCard(title: L10n.text("保存、备份与导入配置文件"), systemImage: "externaldrive.badge.checkmark") {
                HStack(spacing: 10) {
                    Button {
                        engine.saveAllConfiguration()
                        importExportFeedback = L10n.interpolate("已将当前全部设置、{0} 个校准锚点与 {1} 个预设保存到本地存储。", engine.calibrationStore.points.count, engine.presetStore.presets.count)
                    } label: {
                        Label(L10n.text("立即保存全部配置"), systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        exportConfigFile()
                    } label: {
                        Label(L10n.text("导出配置文件 (.json)..."), systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        importConfigFile()
                    } label: {
                        Label(L10n.text("从文件导入配置..."), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button(role: .destructive) {
                        showResetConfirmation = true
                    } label: {
                        Label(L10n.text("恢复默认设置"), systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)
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

            SettingsCard(title: L10n.text("系统启动、快捷键与硬件状态诊断"), systemImage: "stethoscope") {
                Toggle(
                    L10n.text("登录 macOS 时自动启动 LuxLink（无 Dock 常驻）"),
                    isOn: Binding(
                        get: { engine.isLaunchAtLoginEnabled },
                        set: { engine.setLaunchAtLogin($0) }
                    )
                )

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    if let display = engine.connectedDisplay {
                        LabeledContent(L10n.text("已识别外接显示器"), value: display.displayName)
                        LabeledContent(L10n.text("接口通道"), value: display.isHDMIConverter ? L10n.text("原生 HDMI (0xB7)") : "DP / USB-C (0x37)")
                        LabeledContent(L10n.text("双向 DDC/CI 读取"), value: display.supportsDDCRead ? L10n.text("支持") : L10n.text("仅写入模式"))
                        LabeledContent(
                            L10n.text("支持的控制指令"),
                            value: supportedFeaturesSummary(for: display)
                        )
                    } else {
                        Text(L10n.text("当前未检测到外接显示器 DDC/CI 通道"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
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

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("零权限快捷键 & 命令行 CLI（无需辅助功能权限）"))
                        .font(.caption.weight(.semibold))
                    Text(L10n.text("• 0% 以下进入/退出软件压暗：⌥F1 / ⌥F2 或 ⌃⌥↓ / ⌃⌥↑（在 0% 时直接连按 F1 也可触发）"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(L10n.text("• 命令行终端控制：luxlink status | luxlink set brightness 55 | luxlink step down | luxlink settings | luxlink save"))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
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

// MARK: - 通用设置卡片与参数滑块容器

struct SettingsCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ParameterSliderRow: View {
    let title: String
    let subtitle: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(valueText)
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Slider(value: $value, in: range, step: step)
                .controlSize(.small)
        }
    }
}
