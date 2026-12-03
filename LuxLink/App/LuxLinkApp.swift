import AppIntents
import SwiftUI

/// LuxLink 菜单栏应用定义（由 main.swift 在非 CLI 模式下启动）
struct LuxLinkApp: App {
    @AppStorage(L10n.preferenceKey) private var language: AppLanguage = .system
    @State private var syncEngine: SyncEngine
    @State private var settingsWindowController: MainSettingsWindowController

    init() {
        let engine = SyncEngine()
        AppDependencyManager.shared.add(dependency: engine)
        engine.start()
        let controller = MainSettingsWindowController(engine: engine)
        _syncEngine = State(initialValue: engine)
        _settingsWindowController = State(initialValue: controller)
    }

    var body: some Scene {
        let activeLanguage = AppLanguage.resolve(language)
        MenuBarExtra {
            MenuBarContentView(engine: syncEngine) {
                settingsWindowController.openSettings()
            }
            .environment(\.locale, activeLanguage.locale)
            .id(activeLanguage)
        } label: {
            if syncEngine.menuBarConfiguration.showBrightnessInMenuBarIcon {
                Label("\(syncEngine.unifiedExternalBrightness)%", systemImage: menuBarIconName)
                    .labelStyle(.titleAndIcon)
                    .monospacedDigit()
                    .accessibilityLabel(L10n.text("LuxLink 双屏亮度同步", language: activeLanguage))
                    .accessibilityValue("\(syncEngine.unifiedExternalBrightness)%")
            } else {
                Image(systemName: menuBarIconName)
                    .accessibilityLabel(L10n.text("LuxLink 双屏亮度同步", language: activeLanguage))
                    .accessibilityValue("\(syncEngine.unifiedExternalBrightness)%")
            }
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarIconName: String {
        if syncEngine.isFacelightActive {
            return "flashlight.on.fill"
        }
        if !syncEngine.canAdjustExternalBrightness {
            return "display.trianglebadge.exclamationmark"
        }
        switch syncEngine.syncMode {
        case .synced: return "sun.max.fill"
        case .clock: return "clock.badge.checkmark.fill"
        case .manual: return "sun.max"
        }
    }
}
