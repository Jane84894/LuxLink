import AppKit
import SwiftUI

/// 精简后的状态栏弹出控制面板：保留高频核心调节，完整功能与布局自定义收纳于「主设置」窗口
struct MenuBarContentView: View {
    @Bindable var engine: SyncEngine
    let onOpenMainSettings: () -> Void

    var body: some View {
        let visibleComponents = engine.menuBarConfiguration.components.filter(\.isVisible)

        VStack(alignment: .leading, spacing: 10) {
            headerSection

            if visibleComponents.isEmpty {
                emptyComponentsNotice
            } else if visibleComponents.count > 4 {
                ScrollView {
                    widgetsStack(visibleComponents)
                }
                .frame(maxHeight: 460)
            } else {
                widgetsStack(visibleComponents)
            }

            footerSection
        }
        .padding(12)
        .frame(width: 344)
    }

    private func widgetsStack(_ components: [MenuBarComponentItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(components) { component in
                MenuBarWidgetRenderer(componentID: component.id, engine: engine)
            }
        }
    }

    // MARK: - 顶部标题、连接指示与主设置入口

    private var headerSection: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("LuxLink")
                        .font(.headline)
                    if let display = engine.connectedDisplay {
                        Text(display.isHDMIConverter ? "HDMI" : "DP/USB-C")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }
                }

                HStack(spacing: 5) {
                    Circle()
                        .fill(engine.connectedDisplay != nil ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(engine.connectedDisplay.map { L10n.interpolate("已连接：{0}", $0.displayName) } ?? L10n.text("未检测到外接显示器"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Button {
                onOpenMainSettings()
            } label: {
                Label(L10n.text("主设置"), systemImage: "gearshape.fill")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.text("打开详细主设置（保存配置、底层参数、校准曲线与状态栏组件自定义）"))

            Button {
                engine.refreshConnectionNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.text("重新扫描外接显示器 DDC/CI"))

            Toggle("", isOn: Binding(
                get: { engine.isSyncEnabled },
                set: { engine.isSyncEnabled = $0 }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .help(L10n.text("开启或暂停自动双屏同步"))
        }
    }

    private var emptyComponentsNotice: some View {
        VStack(spacing: 8) {
            Text(L10n.text("当前状态栏卡片已全部隐藏"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(L10n.text("在主设置中启用状态栏组件")) {
                onOpenMainSettings()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 底部精简栏

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if engine.menuBarConfiguration.showCompactFooterStatus,
               let note = engine.statusNote,
               !note.isEmpty {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Divider()

            HStack(spacing: 8) {
                Toggle(
                    L10n.text("开机自启"),
                    isOn: Binding(
                        get: { engine.isLaunchAtLoginEnabled },
                        set: { engine.setLaunchAtLogin($0) }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.caption2)

                Spacer()

                Button(L10n.text("保存配置")) {
                    engine.saveAllConfiguration()
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button(L10n.text("退出")) {
                    engine.cleanupBeforeTerminate()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
    }
}
