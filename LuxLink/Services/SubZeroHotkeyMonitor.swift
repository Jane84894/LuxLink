import AppKit
import Carbon
import Foundation

/// 零权限键盘零下亮度步进监听器（不使用 CGEventTap，也不调用任何辅助功能弹窗 API）
/// 1) 注册免权限 Carbon 全局热键（⌥F1 / ⌥F2 与 ⌃⌥↓ / ⌃⌥↑）直接进入/退出零下软件压暗
/// 2) 被动监听 NSEvent .systemDefined 亮度功能键（若系统环境已放行，在 0% 时再按 F1 也可直接步入软件压暗）
@MainActor
public final class SubZeroHotkeyMonitor {
    private var globalSystemMonitor: Any?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef?] = []

    private let onStepDown: @MainActor () -> Void
    private let onStepUp: @MainActor () -> Void

    public init(
        onStepDown: @escaping @MainActor () -> Void,
        onStepUp: @escaping @MainActor () -> Void
    ) {
        self.onStepDown = onStepDown
        self.onStepUp = onStepUp
    }

    deinit {
        // Hotkey cleanup happens in stop() called before termination or via nonisolated cleanup
    }

    public func start() {
        stop()
        registerSystemDefinedMonitor()
        registerCarbonHotKeys()
    }

    public func stop() {
        if let globalSystemMonitor {
            NSEvent.removeMonitor(globalSystemMonitor)
            self.globalSystemMonitor = nil
        }
        for ref in hotKeyRefs {
            if let ref {
                UnregisterEventHotKey(ref)
            }
        }
        hotKeyRefs.removeAll()
        if let hotKeyHandlerRef {
            RemoveEventHandler(hotKeyHandlerRef)
            self.hotKeyHandlerRef = nil
        }
    }

    // MARK: - 被动监听系统亮度功能键（零弹窗）

    private func registerSystemDefinedMonitor() {
        globalSystemMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.systemDefined]) { [weak self] event in
            // NX_SUBTYPE_AUX_CONTROL_BUTTONS = 8
            guard event.subtype.rawValue == 8 else { return }
            let data1 = event.data1
            let keyCode = (data1 & 0xFFFF0000) >> 16
            let keyFlags = data1 & 0x0000FFFF
            let keyState = (keyFlags & 0xFF00) >> 8
            // keyState == 0x0A 为按下瞬间
            guard keyState == 0x0A else { return }

            // NX_KEYTYPE_BRIGHTNESS_UP = 2, NX_KEYTYPE_BRIGHTNESS_DOWN = 3
            if keyCode == 3 {
                Task { @MainActor [weak self] in
                    self?.onStepDown()
                }
            } else if keyCode == 2 {
                Task { @MainActor [weak self] in
                    self?.onStepUp()
                }
            }
        }
    }

    // MARK: - Carbon 免权限全局热键（⌥F1 / ⌥F2 与 ⌃⌥↓ / ⌃⌥↑）

    private func registerCarbonHotKeys() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyCallback,
            1,
            &eventType,
            userData,
            &hotKeyHandlerRef
        )
        guard status == noErr else { return }

        let sig: OSType = 0x4C584C4B // 'LXLK'
        let bindings: [(id: UInt32, keyCode: UInt32, modifiers: UInt32)] = [
            (1, UInt32(kVK_F1), UInt32(optionKey)),
            (2, UInt32(kVK_F2), UInt32(optionKey)),
            (3, UInt32(kVK_DownArrow), UInt32(controlKey | optionKey)),
            (4, UInt32(kVK_UpArrow), UInt32(controlKey | optionKey))
        ]

        for item in bindings {
            var hotKeyRef: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: sig, id: item.id)
            if RegisterEventHotKey(
                item.keyCode,
                item.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &hotKeyRef
            ) == noErr {
                hotKeyRefs.append(hotKeyRef)
            }
        }
    }

    fileprivate func handleHotKeyID(_ id: UInt32) {
        switch id {
        case 1, 3:
            onStepDown()
        case 2, 4:
            onStepUp()
        default:
            break
        }
    }
}

private func carbonHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let err = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard err == noErr else { return err }
    let monitor = Unmanaged<SubZeroHotkeyMonitor>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        monitor.handleHotKeyID(hotKeyID.id)
    }
    return noErr
}
