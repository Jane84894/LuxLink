import AppKit
import SwiftUI

/// 管理独立「主设置」原生窗口的展示、置前激活与后台无 Dock 图标恢复
@MainActor
final class MainSettingsWindowController: NSObject, NSWindowDelegate {
    private let engine: SyncEngine
    private var settingsWindow: NSWindow?
    nonisolated(unsafe) private var notificationToken: NSObjectProtocol?

    init(engine: SyncEngine) {
        self.engine = engine
        super.init()
        self.notificationToken = NotificationCenter.default.addObserver(
            forName: SyncEngine.openMainSettingsNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.openSettings()
            }
        }
    }

    deinit {
        if let notificationToken {
            NotificationCenter.default.removeObserver(notificationToken)
        }
    }

    func openSettings() {
        let window = ensureWindow()

        // 关闭悬浮中的状态栏弹出窗，避免遮挡主设置窗口
        for candidate in NSApp.windows where candidate !== window && candidate.level.rawValue >= NSWindow.Level.popUpMenu.rawValue && candidate.isVisible {
            candidate.orderOut(nil)
        }

        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = settingsWindow {
            return existing
        }

        let rootView = MainSettingsView(engine: engine) { [weak self] language in
            self?.settingsWindow?.title = L10n.text("LuxLink 主设置", language: language)
        }
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 590),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text("LuxLink 主设置")
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 740, height: 540)
        window.contentViewController = hostingController
        window.delegate = self
        window.center()

        settingsWindow = window
        return window
    }

    func windowWillClose(_ notification: Notification) {
        // 关闭主设置后切回纯后台菜单栏模式（隐藏 Dock 图标）
        DispatchQueue.main.async {
            let hasOtherStandardWindow = NSApp.windows.contains { win in
                win !== self.settingsWindow && win.isVisible && win.styleMask.contains(.titled)
            }
            if !hasOtherStandardWindow && NSApp.activationPolicy() != .accessory {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
}
