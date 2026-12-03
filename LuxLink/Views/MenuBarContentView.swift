import AppKit
import SwiftUI

/// 精简后的状态栏弹出控制面板：采用 macOS 26 Control Center 风格，完整功能与布局自定义收纳于「主设置」窗口
struct MenuBarContentView: View {
    @Bindable var engine: SyncEngine
    let onOpenMainSettings: () -> Void

    var body: some View {
        let visibleComponents = engine.menuBarConfiguration.components.filter(\.isVisible)

        VStack(alignment: .leading, spacing: LuxDesignMetrics.popoverSpacing) {
            headerSection

            if visibleComponents.isEmpty {
                emptyComponentsNotice
            } else if visibleComponents.count > 4 {
                ScrollView {
                    widgetsStack(visibleComponents)
                        .padding(.vertical, 2)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .frame(maxHeight: 470)
            } else {
                widgetsStack(visibleComponents)
            }

            AutomaticBrightnessHoldControl(engine: engine)
            DisplayBrightnessMenuControls(engine: engine)
            footerSection
        }
        .padding(14)
        .frame(width: LuxDesignMetrics.popoverWidth)
    }

    private func widgetsStack(_ components: [MenuBarComponentItem]) -> some View {
        VStack(alignment: .leading, spacing: LuxDesignMetrics.popoverSpacing) {
            ForEach(components) { component in
                MenuBarWidgetRenderer(componentID: component.id, engine: engine)
            }
        }
    }

    // MARK: - 顶部标题、连接指示与玻璃快捷控制群

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("LuxLink")
                    .font(.headline)
                    .foregroundStyle(.primary)

                LuxDisplayConnectionPill(display: engine.connectedDisplay, softwareDisplay: engine.softwareBrightnessDisplay, compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            onOpenMainSettings()
                        } label: {
                            Image(systemName: "gearshape.fill")
                                .font(.caption.weight(.semibold))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("主设置"))
                        .help(L10n.text("打开详细主设置（保存配置、底层参数、校准曲线与状态栏组件自定义）"))

                        Button {
                            engine.refreshConnectionNow()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .frame(width: 16, height: 16)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .controlSize(.small)
                        .accessibilityLabel(L10n.text("重新扫描显示器"))
                        .help(L10n.text("重新扫描外接显示器 DDC/CI"))
                    }
                }

                Toggle(
                    L10n.text("双屏联动"),
                    isOn: Binding(
                        get: { engine.isSyncEnabled },
                        set: { engine.isSyncEnabled = $0 }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(L10n.text("开启或暂停自动双屏同步"))
            }
            .fixedSize()
        }
    }

    private var emptyComponentsNotice: some View {
        LuxPopoverCard(padding: 18) {
            VStack(spacing: 10) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 26, weight: .medium))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.secondary)

                Text(L10n.text("当前状态栏卡片已全部隐藏"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L10n.text("在主设置中启用状态栏组件")) {
                    onOpenMainSettings()
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - 底部精简栏

    private var footerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if engine.menuBarConfiguration.showCompactFooterStatus,
               let note = engine.statusNote,
               !note.isEmpty {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Divider()
                .opacity(0.6)

            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { engine.isLaunchAtLoginEnabled },
                    set: { engine.setLaunchAtLogin($0) }
                )) {
                    Text(L10n.text("开机自启"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                Spacer(minLength: 4)

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button(L10n.text("保存配置")) {
                            engine.saveAllConfiguration()
                        }
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .buttonStyle(.glass)
                        .controlSize(.small)

                        Button(L10n.text("退出")) {
                            engine.cleanupBeforeTerminate()
                            NSApplication.shared.terminate(nil)
                        }
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
                .fixedSize()
            }
        }
    }
}
