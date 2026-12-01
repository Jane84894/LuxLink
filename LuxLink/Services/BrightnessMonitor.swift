import CoreGraphics
import Foundation

/// 通过动态加载私有框架 DisplayServices.framework 轮询 MacBook 内置屏幕实时亮度（0.0~1.0）
/// 同时支持切换系统原生环境光自动亮度补偿（DisplayServicesEnableAmbientLightCompensation），全程不监听键盘事件
public final class BrightnessMonitor: @unchecked Sendable {
    private typealias GetBrightnessFunc = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFunc = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias GetALCEnabledFunc = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Bool>) -> Int32
    private typealias SetALCEnabledFunc = @convention(c) (CGDirectDisplayID, Bool) -> Int32

    private static let frameworkPath = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"

    private let queue = DispatchQueue(label: "com.local.LuxLink.brightnessMonitor", qos: .utility)
    private let frameworkHandle: UnsafeMutableRawPointer?
    private let getBrightnessSymbol: GetBrightnessFunc?
    private let setBrightnessSymbol: SetBrightnessFunc?
    private let getALCEnabledSymbol: GetALCEnabledFunc?
    private let setALCEnabledSymbol: SetALCEnabledFunc?

    private var timer: DispatchSourceTimer?
    private var lastReportedBrightness: Float?
    private var currentChangeThreshold: Float = 0.002
    private var currentOnChange: (@Sendable (Float) -> Void)?

    public init() {
        let handle = dlopen(Self.frameworkPath, RTLD_LAZY)
        self.frameworkHandle = handle
        if let handle {
            self.setBrightnessSymbol = dlsym(handle, "DisplayServicesSetBrightness").map {
                unsafeBitCast($0, to: SetBrightnessFunc.self)
            }
            if let sym = dlsym(handle, "DisplayServicesGetBrightness") {
                self.getBrightnessSymbol = unsafeBitCast(sym, to: GetBrightnessFunc.self)
            } else {
                self.getBrightnessSymbol = nil
            }
            if let sym = dlsym(handle, "DisplayServicesAmbientLightCompensationEnabled") {
                self.getALCEnabledSymbol = unsafeBitCast(sym, to: GetALCEnabledFunc.self)
            } else {
                self.getALCEnabledSymbol = nil
            }
            if let sym = dlsym(handle, "DisplayServicesEnableAmbientLightCompensation") {
                self.setALCEnabledSymbol = unsafeBitCast(sym, to: SetALCEnabledFunc.self)
            } else {
                self.setALCEnabledSymbol = nil
            }
        } else {
            self.getBrightnessSymbol = nil
            self.setBrightnessSymbol = nil
            self.getALCEnabledSymbol = nil
            self.setALCEnabledSymbol = nil
        }
    }

    deinit {
        stopMonitoring()
        if let frameworkHandle {
            dlclose(frameworkHandle)
        }
    }

    /// 立即读取一次内置显示屏的当前亮度（0.0~1.0）
    public func readBuiltInBrightness() -> Float? {
        guard let getBrightnessSymbol, let displayID = findBuiltInDisplayID() else {
            return nil
        }
        var brightness: Float = 0.0
        let status = getBrightnessSymbol(displayID, &brightness)
        guard status == 0 else { return nil }
        return min(max(brightness, 0.0), 1.0)
    }

    /// Adjusts the backlight directly, without generating a system brightness key event.
    func writeBuiltInBrightness(_ brightness: Float) -> Bool {
        guard let setBrightnessSymbol, let displayID = findBuiltInDisplayID() else { return false }
        return setBrightnessSymbol(displayID, brightness.clamped(to: 0...1)) == 0
    }

    /// 查询系统原生“自动调节亮度”开关状态
    public func isSystemAdaptiveBrightnessEnabled() -> Bool? {
        guard let getALCEnabledSymbol, let displayID = findBuiltInDisplayID() else { return nil }
        var enabled = false
        let status = getALCEnabledSymbol(displayID, &enabled)
        return status == 0 ? enabled : nil
    }

    /// 开启或关闭系统原生“自动调节亮度”
    @discardableResult
    public func setSystemAdaptiveBrightness(_ enabled: Bool) -> Bool {
        guard let setALCEnabledSymbol, let displayID = findBuiltInDisplayID() else { return false }
        return setALCEnabledSymbol(displayID, enabled) == 0
    }

    /// 开始后台轮询内置屏亮度（默认 150ms 间隔，属于 150ms~200ms 目标区间）
    public func startMonitoring(
        interval: TimeInterval = 0.15,
        changeThreshold: Float = 0.002,
        emitInitial: Bool = true,
        onChange: @escaping @Sendable (Float) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            self.timer?.cancel()
            self.currentChangeThreshold = changeThreshold
            self.currentOnChange = onChange

            if let initial = self.readBuiltInBrightness() {
                self.lastReportedBrightness = initial
                if emitInitial {
                    onChange(initial)
                }
            }

            let source = DispatchSource.makeTimerSource(queue: self.queue)
            let intervalMs = max(50, Int((interval * 1000.0).rounded()))
            source.schedule(
                deadline: .now() + .milliseconds(intervalMs),
                repeating: .milliseconds(intervalMs),
                leeway: .milliseconds(20)
            )
            source.setEventHandler { [weak self] in
                guard let self, let current = self.readBuiltInBrightness() else { return }
                if let last = self.lastReportedBrightness, abs(current - last) < changeThreshold {
                    return
                }
                self.lastReportedBrightness = current
                onChange(current)
            }
            self.timer = source
            source.resume()
        }
    }

    /// 在运行期间动态更新轮询周期，而不重复发送初始回调
    public func updatePollingInterval(_ interval: TimeInterval) {
        queue.async { [weak self] in
            guard let self, self.timer != nil, let onChange = self.currentOnChange else { return }
            let threshold = self.currentChangeThreshold
            self.startMonitoring(
                interval: interval,
                changeThreshold: threshold,
                emitInitial: false,
                onChange: onChange
            )
        }
    }

    public func stopMonitoring() {
        queue.async { [weak self] in
            self?.timer?.cancel()
            self?.timer = nil
        }
    }

    private func findBuiltInDisplayID() -> CGDirectDisplayID? {
        var displayCount: UInt32 = 0
        var activeDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &activeDisplays, &displayCount) == .success else {
            return nil
        }
        for i in 0..<Int(displayCount) {
            let id = activeDisplays[i]
            if CGDisplayIsBuiltin(id) != 0 {
                return id
            }
        }
        return nil
    }
}
