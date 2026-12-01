import AppKit
import CoreGraphics
import Foundation
import QuartzCore

/// 单个屏幕顶部亮度提示条的数据快照
public struct OSDItemState: Equatable, Sendable {
    public let title: String
    public let isBuiltIn: Bool
    public let brightnessPercent: Int

    public var isSubZero: Bool {
        brightnessPercent < 0
    }

    /// 正值区按 0...100 映射；零下软件压暗区按 0...85 深度比例填充
    public var progress: Double {
        if isSubZero {
            return Double(min(85, -brightnessPercent)) / 85.0
        }
        return Double(min(max(brightnessPercent, 0), 100)) / 100.0
    }

    public var valueText: String {
        "\(brightnessPercent)%"
    }

    public init(title: String, isBuiltIn: Bool, brightnessPercent: Int) {
        self.title = title
        self.isBuiltIn = isBuiltIn
        self.brightnessPercent = max(-85, min(100, brightnessPercent))
    }
}

/// 在所有在线显示器顶部同步弹出轻量级无焦点毛玻璃亮度条的控制器
@MainActor
public final class BrightnessOSDController {
    private static let panelWidth: CGFloat = 268
    private static let panelHeight: CGFloat = 38
    private static let topMargin: CGFloat = 10
    nonisolated public static let defaultHideDelay: TimeInterval = 1.55

    private var panels: [CGDirectDisplayID: OSDHUDPanel] = [:]
    private var hideWorkItem: DispatchWorkItem?
    private var presentationGeneration: UInt64 = 0
    private let systemOSDSuppressor = SystemOSDSuppressor()

    public private(set) var isVisible: Bool = false
    public private(set) var lastStatesByDisplayID: [CGDirectDisplayID: OSDItemState] = [:]

    public init() {}

    /// 构造每个屏幕对应的展示状态并在屏幕顶部同步显示或刷新亮度条
    public func show(
        builtInPercent: Int,
        externalPercent: Int,
        externalName: String?,
        hideDelay: TimeInterval = 1.55,
        suppressSystemOSD: Bool = true
    ) {
        presentationGeneration &+= 1
        let generation = presentationGeneration
        hideWorkItem?.cancel()

        var updatedStates: [CGDirectDisplayID: OSDItemState] = [:]
        var activeDisplayIDs = Set<CGDirectDisplayID>()

        let screens = NSApp != nil ? NSScreen.screens : []
        for screen in screens {
            guard let displayID = screen.displayID else { continue }
            activeDisplayIDs.insert(displayID)

            let isBuiltIn = CGDisplayIsBuiltin(displayID) != 0
            let title = isBuiltIn ? L10n.text("内屏") : (externalName?.isEmpty == false ? externalName! : screen.localizedName)
            let percent = isBuiltIn ? builtInPercent : externalPercent
            let state = OSDItemState(title: title, isBuiltIn: isBuiltIn, brightnessPercent: percent)
            updatedStates[displayID] = state

            let panel = panelForScreen(displayID: displayID)
            panel.update(state: state, on: screen)
            panel.presentAnimated()
        }

        // 清理已断开显示器的旧面板
        let staleIDs = panels.keys.filter { !activeDisplayIDs.contains($0) }
        for staleID in staleIDs {
            panels[staleID]?.orderOut(nil)
            panels[staleID]?.close()
            panels.removeValue(forKey: staleID)
        }

        lastStatesByDisplayID = updatedStates
        isVisible = true

        guard NSApp != nil else { return }

        if suppressSystemOSD {
            systemOSDSuppressor.fadeSystemOSD(for: Array(activeDisplayIDs))
        }

        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.fadeOutIfMatching(generation: generation)
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hideDelay, execute: work)
    }

    /// 立即隐藏并清理全部屏幕上的亮度提示条
    public func hideImmediately() {
        presentationGeneration &+= 1
        hideWorkItem?.cancel()
        hideWorkItem = nil
        isVisible = false

        for panel in panels.values {
            panel.alphaValue = 0
            panel.orderOut(nil)
        }
    }

    /// 退出前释放面板资源
    public func cleanup() {
        hideImmediately()
        for panel in panels.values {
            panel.close()
        }
        panels.removeAll()
    }

    private func panelForScreen(displayID: CGDirectDisplayID) -> OSDHUDPanel {
        if let existing = panels[displayID] {
            return existing
        }
        let created = OSDHUDPanel(width: Self.panelWidth, height: Self.panelHeight, topMargin: Self.topMargin)
        panels[displayID] = created
        return created
    }

    private func fadeOutIfMatching(generation: UInt64) {
        guard generation == presentationGeneration else { return }
        isVisible = false

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.28
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            for panel in panels.values {
                panel.animator().alphaValue = 0
            }
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                for panel in self.panels.values {
                    panel.orderOut(nil)
                }
            }
        }
    }
}

/// 单个屏幕顶部悬浮毛玻璃条面板（不抢焦点、穿透点击、跨全屏 Space 可见）
@MainActor
private final class OSDHUDPanel: NSPanel {
    private let topMargin: CGFloat
    private let pillView: OSDPillContentView

    init(width: CGFloat, height: CGFloat, topMargin: CGFloat) {
        self.topMargin = topMargin
        self.pillView = OSDPillContentView(frame: NSRect(x: 0, y: 0, width: width, height: height))

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        ignoresMouseEvents = true
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        alphaValue = 0

        contentView = pillView
    }

    func update(state: OSDItemState, on screen: NSScreen) {
        let visible = screen.visibleFrame
        let targetOrigin = NSPoint(
            x: round(visible.midX - frame.width / 2),
            y: round(visible.maxY - frame.height - topMargin)
        )
        if frame.origin != targetOrigin {
            setFrameOrigin(targetOrigin)
        }
        pillView.apply(state: state)
    }

    func presentAnimated() {
        if !isVisible {
            alphaValue = 0
            orderFrontRegardless()
        }
        if alphaValue < 0.99 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 1.0
            }
        }
    }
}

/// 毛玻璃胶囊视图：显示屏幕图标 + 名称 + 进度条 + 百分比
@MainActor
private final class OSDPillContentView: NSView {
    private let blurView = NSVisualEffectView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let valueLabel = NSTextField(labelWithString: "")
    private let trackLayer = CALayer()
    private let fillLayer = CALayer()
    private var lastAppliedState: OSDItemState?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupSubviews()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        blurView.frame = bounds
        layoutTrackGeometry()
        if let lastAppliedState {
            updateFillWidth(progress: lastAppliedState.progress, animated: false)
        }
    }

    func apply(state: OSDItemState) {
        let symbolName: String
        if state.isSubZero {
            symbolName = "moon.stars.fill"
        } else if state.isBuiltIn {
            symbolName = "sun.max.fill"
        } else {
            symbolName = "display"
        }

        if let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: state.title) {
            let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
            iconView.image = symbol.withSymbolConfiguration(config)
        }
        iconView.contentTintColor = state.isSubZero ? NSColor.systemPurple : NSColor.labelColor.withAlphaComponent(0.92)

        titleLabel.stringValue = state.title
        valueLabel.stringValue = state.valueText
        valueLabel.textColor = state.isSubZero ? NSColor.systemPurple : NSColor.labelColor.withAlphaComponent(0.92)

        fillLayer.backgroundColor = (
            state.isSubZero
                ? NSColor.systemPurple.withAlphaComponent(0.92)
                : NSColor.labelColor.withAlphaComponent(0.90)
        ).cgColor

        let shouldAnimateFill = lastAppliedState != nil
        lastAppliedState = state
        updateFillWidth(progress: state.progress, animated: shouldAnimateFill)
    }

    private func setupSubviews() {
        blurView.translatesAutoresizingMaskIntoConstraints = false
        blurView.material = .hudWindow
        blurView.blendingMode = .behindWindow
        blurView.state = .active
        blurView.wantsLayer = true
        blurView.layer?.cornerRadius = frame.height / 2
        blurView.layer?.cornerCurve = .continuous
        blurView.layer?.masksToBounds = true
        blurView.layer?.borderWidth = 0.75
        blurView.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        addSubview(blurView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = NSColor.labelColor.withAlphaComponent(0.88)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)
        valueLabel.alignment = .right
        valueLabel.setContentHuggingPriority(.required, for: .horizontal)

        let trackContainer = NSView()
        trackContainer.translatesAutoresizingMaskIntoConstraints = false
        trackContainer.wantsLayer = true
        trackContainer.setContentCompressionResistancePriority(.required, for: .horizontal)

        trackLayer.backgroundColor = NSColor.labelColor.withAlphaComponent(0.16).cgColor
        trackLayer.masksToBounds = true
        trackContainer.layer?.addSublayer(trackLayer)

        fillLayer.masksToBounds = true
        trackLayer.addSublayer(fillLayer)

        blurView.addSubview(iconView)
        blurView.addSubview(titleLabel)
        blurView.addSubview(trackContainer)
        blurView.addSubview(valueLabel)

        NSLayoutConstraint.activate([
            blurView.leadingAnchor.constraint(equalTo: leadingAnchor),
            blurView.trailingAnchor.constraint(equalTo: trailingAnchor),
            blurView.topAnchor.constraint(equalTo: topAnchor),
            blurView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconView.leadingAnchor.constraint(equalTo: blurView.leadingAnchor, constant: 13),
            iconView.centerYAnchor.constraint(equalTo: blurView.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 15),
            iconView.heightAnchor.constraint(equalToConstant: 15),

            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: blurView.centerYAnchor),
            titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 66),

            trackContainer.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            trackContainer.centerYAnchor.constraint(equalTo: blurView.centerYAnchor),
            trackContainer.heightAnchor.constraint(equalToConstant: 6),
            trackContainer.widthAnchor.constraint(greaterThanOrEqualToConstant: 88),

            valueLabel.leadingAnchor.constraint(equalTo: trackContainer.trailingAnchor, constant: 8),
            valueLabel.trailingAnchor.constraint(equalTo: blurView.trailingAnchor, constant: -13),
            valueLabel.centerYAnchor.constraint(equalTo: blurView.centerYAnchor),
            valueLabel.widthAnchor.constraint(equalToConstant: 36)
        ])
    }

    private func layoutTrackGeometry() {
        guard let containerLayer = trackLayer.superlayer else { return }
        let bounds = containerLayer.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.frame = bounds
        trackLayer.cornerRadius = bounds.height / 2
        fillLayer.cornerRadius = bounds.height / 2
        CATransaction.commit()
    }

    private func updateFillWidth(progress: Double, animated: Bool) {
        layoutSubtreeIfNeeded()
        layoutTrackGeometry()
        let clamped = max(0.0, min(1.0, progress))
        let totalWidth = trackLayer.bounds.width
        let targetWidth = max(clamped > 0.001 ? 6 : 0, totalWidth * clamped)
        let targetFrame = CGRect(x: 0, y: 0, width: targetWidth, height: trackLayer.bounds.height)

        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.08)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        } else {
            CATransaction.setDisableActions(true)
        }
        fillLayer.frame = targetFrame
        CATransaction.commit()
    }
}

/// 通过 macOS 官方内置的 OSD.framework 私有类在支持经典 OSDUIHelper 的系统版本上淡出系统亮度浮窗
/// （macOS 26/27 将硬件按键 HUD 移入受保护系统进程后，不使用 CGEventTap 拦截按键则无法屏蔽硬件 F1/F2 的系统 HUD）
@MainActor
private final class SystemOSDSuppressor {
    private static let frameworkPath = "/System/Library/PrivateFrameworks/OSD.framework/OSD"
    private typealias FadeIMP = @convention(c) (AnyObject, Selector, CGDirectDisplayID) -> Void

    private var didLoadFramework = false
    private weak var osdManagerObject: AnyObject?
    private var fadeSelector: Selector?
    private var fadeImplementation: FadeIMP?

    func fadeSystemOSD(for displayIDs: [CGDirectDisplayID]) {
        prepareIfNeeded()
        guard let manager = osdManagerObject,
              let sel = fadeSelector,
              let imp = fadeImplementation else {
            return
        }
        for displayID in displayIDs {
            imp(manager, sel, displayID)
        }
    }

    private func prepareIfNeeded() {
        guard !didLoadFramework else { return }
        didLoadFramework = true

        guard dlopen(Self.frameworkPath, RTLD_LAZY) != nil,
              let cls = NSClassFromString("OSDManager") else {
            return
        }

        let sharedSel = NSSelectorFromString("sharedManager")
        let fadeSel = NSSelectorFromString("fadeClassicImageOnDisplay:")
        guard (cls as AnyObject).responds(to: sharedSel),
              let manager = (cls as AnyObject).perform(sharedSel)?.takeUnretainedValue(),
              manager.responds(to: fadeSel) else {
            return
        }

        let impPtr = class_getMethodImplementation(cls, fadeSel)
        self.osdManagerObject = manager
        self.fadeSelector = fadeSel
        self.fadeImplementation = unsafeBitCast(impPtr, to: FadeIMP.self)
    }
}
