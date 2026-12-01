import SwiftUI

/// LuxLink 菜单栏应用定义（由 main.swift 在非 CLI 模式下启动）
struct LuxLinkApp: App {
    @State private var syncEngine: SyncEngine
    @State private var settingsWindowController: MainSettingsWindowController

    init() {
        let engine = SyncEngine()
        engine.start()
        let controller = MainSettingsWindowController(engine: engine)
        _syncEngine = State(initialValue: engine)
        _settingsWindowController = State(initialValue: controller)
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(engine: syncEngine) {
                settingsWindowController.openSettings()
            }
        } label: {
            if syncEngine.menuBarConfiguration.showBrightnessInMenuBarIcon {
                Label("\(syncEngine.unifiedExternalBrightness)%", systemImage: menuBarIconName)
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel("LuxLink 双屏亮度同步")
            } else {
                Image(systemName: menuBarIconName)
                    .accessibilityLabel("LuxLink 双屏亮度同步")
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarIconName: String {
        if syncEngine.isFacelightActive {
            return "flashlight.on.fill"
        }
        if syncEngine.connectedDisplay == nil {
            return "display.trianglebadge.exclamationmark"
        }
        switch syncEngine.syncMode {
        case .synced: return "sun.max.fill"
        case .clock: return "clock.badge.checkmark.fill"
        case .manual: return "sun.max"
        }
    }
}
