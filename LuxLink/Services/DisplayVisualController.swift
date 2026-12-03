import AppKit
import CoreGraphics
import Foundation

/// 基于 CoreGraphics Gamma 公式的零下软件压暗与夜间护眼白点计算器
public struct GammaAdjustmentFormula: Equatable, Sendable {
    public let redMax: Float
    public let greenMax: Float
    public let blueMax: Float

    public static let identity = GammaAdjustmentFormula(redMax: 1.0, greenMax: 1.0, blueMax: 1.0)

    /// 计算 Gamma RGB 最大上限值（支持浮点精度以供 30fps 平滑过渡插值）
    public static func compute(subZeroDimming: Double, nightModeWarmth: Double) -> GammaAdjustmentFormula {
        let dimRatio = Float(min(max(subZeroDimming, 0.0), 85.0)) / 100.0
        let warmthRatio = Float(min(max(nightModeWarmth, 0.0), 100.0)) / 100.0

        let luminanceScale = max(0.10, 1.0 - dimRatio)
        let red = luminanceScale
        let green = max(0.06, luminanceScale * (1.0 - 0.18 * warmthRatio))
        let blue = max(0.05, luminanceScale * (1.0 - 0.45 * warmthRatio))
        return GammaAdjustmentFormula(redMax: red, greenMax: green, blueMax: blue)
    }

    public static func compute(subZeroDimming: Int, nightModeWarmth: Int) -> GammaAdjustmentFormula {
        compute(subZeroDimming: Double(subZeroDimming), nightModeWarmth: Double(nightModeWarmth))
    }
}

/// 负责屏幕软件调光（Sub-zero Dimming）、夜间护眼 Gamma（Night Mode）、系统 Night Shift / True Tone 联动及安全软件黑屏
@MainActor
public final class DisplayVisualController {
    private var gammaDisplayIDs: Set<CGDirectDisplayID> = []
    private var dimmingWindow: NSWindow?

    public init() {}

    /// 应用软件 Gamma 压暗与护眼暖色（支持连续浮点数值以实现顺滑淡入淡出）
    public func applyGamma(
        displayID: CGDirectDisplayID?,
        subZeroDimming: Double,
        nightModeWarmth: Double,
        applyToAllDisplays: Bool = false,
        softwareBrightnessDisplayID: CGDirectDisplayID? = nil,
        independentlyDimmedDisplays: Set<CGDirectDisplayID> = []
    ) {
        let effectiveDimming = min(max(subZeroDimming, 0.0), 85.0)
        let effectiveWarmth = min(max(nightModeWarmth, 0.0), 100.0)

        let targetIDs: [CGDirectDisplayID]
        if applyToAllDisplays {
            var count: UInt32 = 0
            var list = [CGDirectDisplayID](repeating: 0, count: 16)
            CGGetActiveDisplayList(16, &list, &count)
            targetIDs = Array(list.prefix(Int(count)))
        } else if let displayID {
            targetIDs = [displayID]
        } else {
            targetIDs = []
        }

        func dimming(for id: CGDirectDisplayID) -> Double {
            if id == softwareBrightnessDisplayID || independentlyDimmedDisplays.contains(id) { return 0 }
            return effectiveDimming
        }
        let adjustedIDs = targetIDs.filter { effectiveWarmth > 0.05 || dimming(for: $0) > 0.05 }
        if !gammaDisplayIDs.isSubset(of: adjustedIDs) {
            restoreSystemGamma()
        }

        for id in adjustedIDs {
            let formula = GammaAdjustmentFormula.compute(
                subZeroDimming: dimming(for: id),
                nightModeWarmth: effectiveWarmth
            )
            if CGSetDisplayTransferByFormula(
                id,
                0.0, formula.redMax, 1.0,
                0.0, formula.greenMax, 1.0,
                0.0, formula.blueMax, 1.0
            ) == .success {
                gammaDisplayIDs.insert(id)
            }
        }
    }

    nonisolated static func softwareDimmingOpacity(brightness: Int, subZeroDimming: Double) -> Double {
        // Reserve some visible output at 0%, then continue dimming below zero.
        let brightnessScale = 0.25 + 0.75 * Double(brightness.clamped(to: 0...100)) / 100.0
        let subZeroScale = 1.0 - min(max(subZeroDimming, 0.0), 85.0) / 100.0
        return 1.0 - brightnessScale * subZeroScale
    }

    func applySoftwareBrightness(displayID: CGDirectDisplayID?, brightness: Int, subZeroDimming: Double) {
        let opacity = Self.softwareDimmingOpacity(brightness: brightness, subZeroDimming: subZeroDimming)
        applyDimmingOpacity(displayID: displayID, opacity: opacity)
    }

    func applyDimmingOpacity(displayID: CGDirectDisplayID?, opacity: Double) {
        guard opacity > 0, let displayID, NSApp != nil,
              CGDisplayIsActive(displayID) != 0, CGDisplayIsBuiltin(displayID) == 0, CGDisplayIsInMirrorSet(displayID) == 0,
              let screen = NSScreen.screens.first(where: { $0.displayID == displayID }) else {
            clearSoftwareBrightness()
            return
        }

        let window: NSWindow
        if let dimmingWindow {
            window = dimmingWindow
        } else {
            window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.animationBehavior = .none
            window.level = .statusBar
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            window.isExcludedFromWindowsMenu = true
            dimmingWindow = window
        }
        if window.frame != screen.frame {
            window.setFrame(screen.frame, display: false)
        }
        window.alphaValue = opacity
        if !window.isVisible {
            window.orderFrontRegardless()
        }
    }

    func clearSoftwareBrightness() {
        dimmingWindow?.close()
        dimmingWindow = nil
    }

    /// 恢复系统原生 ColorSync 色彩查找表（App 退出或关闭软件调光时调用）
    public func restoreSystemGamma() {
        guard !gammaDisplayIDs.isEmpty else { return }
        CGDisplayRestoreColorSyncSettings()
        gammaDisplayIDs.removeAll()
    }
}

/// 通过 CoreBrightness.framework 动态读写系统 Night Shift 与 True Tone 状态
public final class SystemBrightnessBridge {
    private typealias BoolSetterIMP = @convention(c) (AnyObject, Selector, Bool) -> Bool
    private typealias BlueLightStatusIMP = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer) -> Bool

    private let blueLightClient: NSObject?
    private let trueToneClient: NSObject?

    public init() {
        _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY)
        if let cls = NSClassFromString("CBBlueLightClient") as? NSObject.Type {
            self.blueLightClient = cls.init()
        } else {
            self.blueLightClient = nil
        }
        if let cls = NSClassFromString("CBTrueToneClient") as? NSObject.Type {
            self.trueToneClient = cls.init()
        } else {
            self.trueToneClient = nil
        }
    }

    public var isNightShiftSupported: Bool { blueLightClient != nil }

    public var isTrueToneSupported: Bool {
        guard let trueToneClient else { return false }
        return (trueToneClient.value(forKey: "supported") as? Bool) ?? false
    }

    public func isNightShiftEnabled() -> Bool {
        guard let client = blueLightClient else { return false }
        let sel = NSSelectorFromString("getBlueLightStatus:")
        guard let imp = class_getMethodImplementation(type(of: client), sel) else { return false }
        let fn = unsafeBitCast(imp, to: BlueLightStatusIMP.self)
        var statusBuffer = [UInt8](repeating: 0, count: 64)
        let ok = statusBuffer.withUnsafeMutableBytes { ptr in
            fn(client, sel, ptr.baseAddress!)
        }
        // CBBlueLightStatus 结构体前两字节为 active 与 enabled
        return ok && (statusBuffer[0] != 0 || statusBuffer[1] != 0)
    }

    @discardableResult
    public func setNightShiftEnabled(_ enabled: Bool) -> Bool {
        guard let client = blueLightClient else { return false }
        let sel = NSSelectorFromString("setEnabled:")
        guard let imp = class_getMethodImplementation(type(of: client), sel) else { return false }
        let fn = unsafeBitCast(imp, to: BoolSetterIMP.self)
        return fn(client, sel, enabled)
    }

    public func isTrueToneEnabled() -> Bool {
        guard let client = trueToneClient else { return false }
        return (client.value(forKey: "enabled") as? Bool) ?? false
    }

    @discardableResult
    public func setTrueToneEnabled(_ enabled: Bool) -> Bool {
        guard let client = trueToneClient else { return false }
        let sel = NSSelectorFromString("setEnabled:")
        guard let imp = class_getMethodImplementation(type(of: client), sel) else { return false }
        let fn = unsafeBitCast(imp, to: BoolSetterIMP.self)
        return fn(client, sel, enabled)
    }
}

/// 安全软件黑屏与清洁模式遮罩管理器（不发送危险的硬件 VCP 0xD6 指令）
@MainActor
public final class BlackOutOverlayManager {
    private var windows: [OverlayBlackWindow] = []
    private var keyMonitor: Any?

    public private(set) var isActive: Bool = false

    public init() {}

    /// 对指定屏幕列表启用纯黑软件遮罩，支持 Esc 键或点击提示退出
    public func activate(on displayIDs: [CGDirectDisplayID], title: String, onExit: @escaping @MainActor () -> Void) {
        deactivate()
        let targetScreens = NSScreen.screens.filter { screen in
            guard let id = screen.displayID else { return false }
            return displayIDs.contains(id)
        }
        guard !targetScreens.isEmpty else { return }

        for screen in targetScreens {
            let win = OverlayBlackWindow(screen: screen, hintTitle: title, onExit: onExit)
            win.makeKeyAndOrderFront(nil)
            windows.append(win)
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Esc 键 (keyCode 53) 随时安全退出软件黑屏
            if event.keyCode == 53 {
                Task { @MainActor in onExit() }
                return nil
            }
            return event
        }
        isActive = true
    }

    public func deactivate() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        for win in windows {
            win.orderOut(nil)
            win.close()
        }
        windows.removeAll()
        isActive = false
    }
}

private final class OverlayBlackWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    init(screen: NSScreen, hintTitle: String, onExit: @escaping @MainActor () -> Void) {
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        self.level = .screenSaver
        self.backgroundColor = .black
        self.isOpaque = true
        self.hasShadow = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.isReleasedWhenClosed = false

        let container = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.black.cgColor

        let pillGlassView = NSGlassEffectView()
        pillGlassView.translatesAutoresizingMaskIntoConstraints = false
        pillGlassView.style = .regular
        pillGlassView.cornerRadius = 18
        pillGlassView.tintColor = NSColor(white: 0.18, alpha: 0.52)

        let pillContentContainer = NSView()
        pillContentContainer.translatesAutoresizingMaskIntoConstraints = false
        pillGlassView.contentView = pillContentContainer

        let button = OverlayExitButton(
            title: L10n.interpolate("{0} · 点击此处或按 Esc 恢复显示", hintTitle),
            target: nil,
            action: nil
        )
        button.isBordered = false
        button.setButtonType(.momentaryChange)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        if let symbol = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            button.image = symbol.withSymbolConfiguration(config)
        }
        button.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        button.contentTintColor = NSColor.white.withAlphaComponent(0.86)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.action = #selector(ExitActionTarget.handleExit)
        let actionTarget = ExitActionTarget(onExit: onExit)
        button.target = actionTarget
        objc_setAssociatedObject(button, &ExitActionTarget.associationKey, actionTarget, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        pillContentContainer.addSubview(button)
        container.addSubview(pillGlassView)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: pillContentContainer.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: pillContentContainer.trailingAnchor),
            button.topAnchor.constraint(equalTo: pillContentContainer.topAnchor),
            button.bottomAnchor.constraint(equalTo: pillContentContainer.bottomAnchor),

            pillGlassView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            pillGlassView.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -48)
        ])

        self.contentView = container
    }
}

private final class OverlayExitButton: NSButton {
    private static let horizontalPadding: CGFloat = 18
    private static let verticalPadding: CGFloat = 9

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        let width = base.width == NSView.noIntrinsicMetric ? NSView.noIntrinsicMetric : base.width + Self.horizontalPadding * 2
        let height = base.height == NSView.noIntrinsicMetric ? NSView.noIntrinsicMetric : base.height + Self.verticalPadding * 2
        return NSSize(width: width, height: height)
    }
}

private final class ExitActionTarget: NSObject {
    static var associationKey: UInt8 = 0
    let onExit: @MainActor () -> Void

    init(onExit: @escaping @MainActor () -> Void) {
        self.onExit = onExit
    }

    @objc func handleExit() {
        Task { @MainActor in onExit() }
    }
}

public extension NSScreen {
    var displayID: CGDirectDisplayID? {
        guard let num = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return nil
        }
        return CGDirectDisplayID(num.uint32Value)
    }
}
