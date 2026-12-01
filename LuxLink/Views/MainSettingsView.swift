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

/// 独立详细「主设置」窗口：集中管理状态栏自定义、底层参数、完整曲线、画质预设、多屏拓扑与配置文件保存/导入导出
struct MainSettingsView: View {
    @Bindable var engine: SyncEngine
    let updateWindowTitle: (AppLanguage) -> Void
    @AppStorage(L10n.preferenceKey) private var language: AppLanguage = .system
    @State private var selectedCategory: MainSettingsCategory = .syncAndParams

    var body: some View {
        let activeLanguage = AppLanguage.resolve(language)
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("LuxLink")
                            .font(.headline)
                        Text(L10n.text("双屏亮度联动"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)

                List(MainSettingsCategory.allCases, selection: $selectedCategory) { category in
                    Label(category.title, systemImage: category.systemImage)
                        .tag(category)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 175, ideal: 195, max: 225)
        } detail: {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        detailHeader
                        detailContent
                            .id(activeLanguage)
                    }
                    .padding(18)
                }

                Divider()

                settingsBottomBar
            }
        }
        .frame(minWidth: 760, idealWidth: 840, minHeight: 560, idealHeight: 610)
        .environment(\.locale, activeLanguage.locale)
        .onChange(of: activeLanguage) { _, newLanguage in
            updateWindowTitle(newLanguage)
            engine.clearStatusNote()
        }
    }

    private var detailHeader: some View {
        HStack {
            Label(selectedCategory.title, systemImage: selectedCategory.systemImage)
                .font(.title2.weight(.semibold))
            Spacer()
            if let display = engine.connectedDisplay {
                Text("\(display.displayName) · \(display.isHDMIConverter ? "HDMI" : "DP/USB-C")")
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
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
            VStack(alignment: .leading, spacing: 14) {
                ColorAndPresetTabView(engine: engine, usesScrollContainer: false)
                SettingsCard(title: L10n.text("对比度、音量与视觉工具"), systemImage: "wrench.and.screwdriver") {
                    MenuBarWidgetRenderer(componentID: .contrast, engine: engine)
                    MenuBarWidgetRenderer(componentID: .volume, engine: engine)
                    MenuBarWidgetRenderer(componentID: .quickActions, engine: engine)
                }
            }
        case .displaysAndClock:
            DisplayManagementTabView(engine: engine, usesScrollContainer: false)
        case .configAndSystem:
            ConfigAndSystemSettingsSection(engine: engine, language: $language)
        }
    }

    private var settingsBottomBar: some View {
        HStack(spacing: 12) {
            if let note = engine.statusNote, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let saved = engine.lastSavedConfigDate {
                let time = saved.formatted(.dateTime.hour().minute().locale(L10n.currentLanguage.locale))
                Text(L10n.interpolate("上次保存：{0}", time))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button(L10n.text("重新扫描显示器")) {
                engine.refreshConnectionNow()
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)

            Button {
                engine.saveAllConfiguration()
            } label: {
                Label(L10n.text("保存全部配置"), systemImage: "checkmark.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }
}
