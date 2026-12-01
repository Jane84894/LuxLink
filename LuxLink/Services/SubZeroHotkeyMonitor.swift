import AppKit
import Carbon
import CoreGraphics
import Foundation

enum BrightnessMediaKey: Int {
    case up = 2
    case down = 3

    init?(event: NSEvent) {
        // NX_SUBTYPE_AUX_CONTROL_BUTTONS
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return nil }
        self.init(rawValue: (event.data1 >> 16) & 0xFFFF)
    }

    func nextBrightness(from brightness: Float, fine: Bool) -> Float {
        let step: Float = fine ? 1.0 / 64 : 1.0 / 16
        return (brightness + (self == .up ? step : -step)).clamped(to: 0...1)
    }
}

/// 注册零下亮度快捷键，也可拦截亮度媒体键以只显示 LuxLink OSD。
@MainActor
public final class SubZeroHotkeyMonitor {
    private var globalSystemMonitor: Any?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var brightnessEventTap: CFMachPort?
    private var brightnessEventSource: CFRunLoopSource?
    private var interceptedKeys = Set<BrightnessMediaKey>()
    var onNativeBrightnessKey: ((BrightnessMediaKey, Bool) -> Bool)?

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
        // The event tap holds an unretained pointer to this monitor.
        if let brightnessEventTap { CFMachPortInvalidate(brightnessEventTap) }
        if let brightnessEventSource { CFRunLoopSourceInvalidate(brightnessEventSource) }
    }

    public func start() {
        stop()
        registerSystemDefinedMonitor()
        registerCarbonHotKeys()
    }

    public func stop() {
        setNativeBrightnessKeyInterception(false)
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
            guard let key = BrightnessMediaKey(event: event), event.data1 & 0xFF00 == 0x0A00 else { return }
            Task { @MainActor [weak self] in
                if key == .down {
                    self?.onStepDown()
                } else {
                    self?.onStepUp()
                }
            }
        }
    }

    @discardableResult
    func setNativeBrightnessKeyInterception(_ enabled: Bool) -> Bool {
        guard enabled else {
            if let brightnessEventSource { CFRunLoopSourceInvalidate(brightnessEventSource) }
            if let brightnessEventTap { CFMachPortInvalidate(brightnessEventTap) }
            brightnessEventSource = nil
            brightnessEventTap = nil
            interceptedKeys.removeAll()
            return false
        }
        if let brightnessEventTap, CFMachPortIsValid(brightnessEventTap) {
            CGEvent.tapEnable(tap: brightnessEventTap, enable: true)
            return CGEvent.tapIsEnabled(tap: brightnessEventTap)
        }
        if brightnessEventTap != nil { setNativeBrightnessKeyInterception(false) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(1) << NSEvent.EventType.systemDefined.rawValue,
            callback: { _, type, event, context in
                let original = Unmanaged.passUnretained(event)
                guard let context else { return original }
                let monitor = Unmanaged<SubZeroHotkeyMonitor>.fromOpaque(context).takeUnretainedValue()
                // The tap source is installed only on the main run loop.
                return MainActor.assumeIsolated {
                    if type == .tapDisabledByTimeout {
                        monitor.setNativeBrightnessKeyInterception(true)
                    }
                    guard type.rawValue == NSEvent.EventType.systemDefined.rawValue,
                          let event = NSEvent(cgEvent: event),
                          monitor.interceptBrightnessEvent(event) else { return original }
                    return nil
                }
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        brightnessEventTap = tap
        brightnessEventSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func interceptBrightnessEvent(_ event: NSEvent) -> Bool {
        guard let key = BrightnessMediaKey(event: event) else { return false }
        let state = event.data1 & 0xFF00
        if state == 0x0B00 {
            return interceptedKeys.remove(key) != nil
        }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        let fine = modifiers == [.option, .shift]
        guard state == 0x0A00, modifiers.isEmpty || fine,
              onNativeBrightnessKey?(key, fine) == true else { return false }
        interceptedKeys.insert(key)
        return true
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
