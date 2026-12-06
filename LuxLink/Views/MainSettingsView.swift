import SwiftUI

enum MainSettingsCategory: String, CaseIterable, Identifiable {
    case syncAndParams = "同步与详细参数"
    case menuBarLayout = "状态栏组件"
    case calibration = "双屏校准曲线"
    case pictureAndPresets = "画质与场景预设"
    case displaysAndClock = "屏幕与昼夜定时"
    case configAndSystem = "配置保存与系统"

    var id: String { rawValue }
    var title: String { L10n.text(rawValue) }

    func title(language: AppLanguage) -> String {
        L10n.text(rawValue, language: language)
    }

    var systemImage: String {
        switch self {
        case .syncAndParams: return "slider.horizontal.3"
        case .menuBarLayout: return "menubar.rectangle"
        case .calibration: return "chart.xyaxis.line"
        case .pictureAndPresets: return "paintpalette"
        case .displaysAndClock: return "display.2"
        case .configAndSystem: return "externaldrive.badge.checkmark"
        }
    }
}

/// 独立详细「主设置」窗口：采用 macOS 26 悬浮液态玻璃侧边栏、统一透明工具栏与同心语义分组卡片
struct MainSettingsView: View {
    @Bindable var engine: SyncEngine
    let updateWindowTitle: (AppLanguage) -> Void
    @AppStorage(L10n.preferenceKey) private var language: AppLanguage = .system
    @State private var selectedCategory: MainSettingsCategory = .syncAndParams
    @State private var dismissedSavedDate: Date?

    init(
        engine: SyncEngine,
        updateWindowTitle: @escaping (AppLanguage) -> Void
    ) {
        self.engine = engine
        self.updateWindowTitle = updateWindowTitle
        self._dismissedSavedDate = State(initialValue: engine.lastSavedConfigDate)
    }

    var body: some View {
        let activeLanguage = AppLanguage.resolve(language)

        NavigationSplitView {
            VStack(spacing: 0) {
                sidebarHeader(language: activeLanguage)

                List(MainSettingsCategory.allCases, selection: $selectedCategory) { category in
                    Label {
                        Text(category.title(language: activeLanguage))
                    } icon: {
                        Image(systemName: category.systemImage)
                            .symbolRenderingMode(.hierarchical)
                    }
                    .tag(category)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 186, ideal: 210, max: 240)
        } detail: {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
                        detailContent
                            .id(activeLanguage)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 58)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])

                floatingStatusToast(language: activeLanguage)
            }
            .navigationTitle(selectedCategory.title(language: activeLanguage))
            .navigationSubtitle(displaySubtitle(language: activeLanguage))
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    LuxDisplayConnectionPill(display: engine.connectedDisplay, softwareDisplay: engine.softwareBrightnessDisplay)
                        .id(activeLanguage)
                        .frame(maxWidth: 210)
                }

                ToolbarSpacer(.flexible)

                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        engine.refreshConnectionNow()
                    } label: {
                        Label(L10n.text("重新扫描显示器", language: activeLanguage), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.glass)
                    .help(L10n.text("重新扫描外接显示器 DDC/CI", language: activeLanguage))

                    Button {
                        engine.saveAllConfiguration()
                    } label: {
                        Label(L10n.text("保存全部配置", language: activeLanguage), systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.glassProminent)
                    .help(L10n.text("保存全部配置", language: activeLanguage))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.locale, activeLanguage.locale)
        .onChange(of: activeLanguage) { _, newLanguage in
            updateWindowTitle(newLanguage)
            engine.clearStatusNote()
        }
        .onChange(of: engine.lastSavedConfigDate) { _, _ in
            dismissedSavedDate = nil
        }
    }

    private func sidebarHeader(language: AppLanguage) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApp?.applicationIconImage ?? NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .shadow(color: Color.black.opacity(0.14), radius: 3, y: 1)

            VStack(alignment: .leading, spacing: 1) {
                Text("LuxLink")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(L10n.text("双屏亮度联动", language: language))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func displaySubtitle(language: AppLanguage) -> String {
        if let display = engine.softwareBrightnessDisplay {
            return "\(display.name) · \(L10n.text("软件调光", language: language))"
        }
        if let display = engine.connectedDisplay {
            let channel = display.isHDMIConverter ? "HDMI" : "DP/USB-C"
            return "\(display.displayName) · \(channel)"
        }
        return L10n.text("未检测到外接显示器", language: language)
    }

    @ViewBuilder
    private func floatingStatusToast(language: AppLanguage) -> some View {
        if let note = engine.statusNote, !note.isEmpty {
            LuxFloatingToast(
                message: note,
                systemImage: "info.circle.fill",
                tint: .accentColor,
                onDismiss: {
                    withAnimation(.snappy(duration: 0.2)) {
                        dismissedSavedDate = engine.lastSavedConfigDate
                        engine.clearStatusNote()
                    }
                }
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let saved = engine.lastSavedConfigDate, dismissedSavedDate != saved {
            let time = saved.formatted(.dateTime.hour().minute().locale(language.locale))
            LuxFloatingToast(
                message: L10n.render(L10n.text("上次保存：{0}", language: language), arguments: [time]),
                systemImage: "checkmark.circle.fill",
                tint: .green,
                onDismiss: {
                    withAnimation(.snappy(duration: 0.2)) {
                        dismissedSavedDate = saved
                    }
                }
            )
            .padding(.horizontal, 18)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch selectedCategory {
        case .syncAndParams:
            SyncParametersSettingsSection(engine: engine)
        case .menuBarLayout:
            MenuBarLayoutSettingsSection(engine: engine)
        case .calibration:
            CalibrationSettingsSection(engine: engine)
        case .pictureAndPresets:
            VStack(alignment: .leading, spacing: LuxDesignMetrics.sectionSpacing) {
                ColorAndPresetTabView(engine: engine, usesScrollContainer: false)
                LuxSectionCard(
                    title: L10n.text("对比度、音量与视觉工具"),
                    systemImage: "wrench.and.screwdriver",
                    iconTint: .accentColor
                ) {
                    MenuBarWidgetRenderer(componentID: .contrast, engine: engine, usesCardContainer: false)
                    Divider()
                        .opacity(0.6)
                    MenuBarWidgetRenderer(componentID: .volume, engine: engine, usesCardContainer: false)
                    Divider()
                        .opacity(0.6)
                    MenuBarWidgetRenderer(componentID: .quickActions, engine: engine, usesCardContainer: false)
                }
            }
        case .displaysAndClock:
            DisplayManagementTabView(engine: engine, usesScrollContainer: false)
            wledSettings
            WLEDColorWidget(control: engine.wledDisplayPower)
        case .configAndSystem:
            ConfigAndSystemSettingsSection(engine: engine, language: $language)
        }
    }

    private var wledSettings: some View {
        @Bindable var control = engine.wledDisplayPower
        return LuxSectionCard(title: L10n.text("WLED 屏幕电源联动"), systemImage: "lightbulb.led") {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(L10n.text("WLED 局域网 IP"))
                    TextField("192.168.1.100", text: $control.address)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 155)
                        .accessibilityLabel(L10n.text("WLED 局域网 IP"))
                    Button(L10n.text("测试连接")) { control.checkConnection() }
                        .disabled(!control.addressIsValid || control.status == .sending)
                }
                Toggle(L10n.text("亮屏开灯，息屏关灯"), isOn: Binding(
                    get: { control.enabled },
                    set: { engine.setWLEDDisplayPowerEnabled($0) }
                ))
                .disabled(!control.addressIsValid)
                Text(L10n.text("仅控制整个 WLED 的电源，不改亮度和色温。Mac 和 WLED 需在同一局域网。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let status = wledStatus(control.status) {
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func wledStatus(_ status: WLEDDisplayPower.Status) -> String? {
        switch status {
        case .idle: return nil
        case .sending: return L10n.text("正在连接 WLED…")
        case .reachable: return L10n.text("WLED 连接正常")
        case .applied(true): return L10n.text("WLED 已开启")
        case .applied(false): return L10n.text("WLED 已关闭")
        case .failed: return L10n.text("未收到 WLED 确认，请检查地址、局域网和本地网络权限。")
        }
    }

}
