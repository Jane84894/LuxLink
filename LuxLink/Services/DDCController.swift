import CoreFoundation
import CoreGraphics
import Foundation
import IOKit

#if canImport(CIOAVService)
import CIOAVService
#endif

/// 基于 Apple Silicon 私有 IOAVService 接口的外接显示器全功能 DDC/CI 控制器
/// 支持亮度(0x10)、对比度(0x12)、音量(0x62)、输入源(0x60)与 RGB 硬件增益(0x16/0x18/0x1A)
/// 全部 I2C 读写在独立串行队列中执行，共享 90ms 全局总线写入节流保护
public final class DDCController: @unchecked Sendable {
    private let serialQueue = DispatchQueue(label: "com.local.LuxLink.ddc.serial", qos: .userInitiated)

    private var avService: CFTypeRef?
    private var displayInfo: ExternalDisplayInfo?
    private var throttler = DDCMultiWriteThrottleState(minimumInterval: 0.08)
    private var vcpMaxValues: [UInt8: Int] = [:]
    private var pendingTrailingWorkItem: DispatchWorkItem?

    /// 当后台写入检测到句柄失效时回调通知上层触发重连
    public var onTransportError: (@Sendable () -> Void)?

    public init() {}

    /// 动态调整 DDC I2C 总线写入最小间隔（强制保留 >=80ms 防闪烁下限）
    public func setMinimumWriteInterval(_ interval: TimeInterval) {
        let safe = max(0.08, min(0.25, interval))
        serialQueue.async { [weak self] in
            self?.throttler.minimumInterval = safe
        }
    }

    /// 扫描 IORegistry 中 DCPAVServiceProxy（Location == External），重建 IOAVService 句柄并探测可用 VCP 功能
    public func reconnectAndInspect(
        fallbackDisplayName: String? = nil,
        completion: @escaping @Sendable (ExternalDisplayInfo?) -> Void
    ) {
        serialQueue.async { [weak self] in
            guard let self else { return }
            self.pendingTrailingWorkItem?.cancel()
            self.pendingTrailingWorkItem = nil
            self.avService = nil
            self.displayInfo = nil
            self.vcpMaxValues.removeAll()
            self.throttler.resetAll()

            guard let match = self.discoverExternalAVService(fallbackDisplayName: fallbackDisplayName) else {
                completion(nil)
                return
            }

            self.avService = match.service

            // 根据是否经过原生 HDMI 桥接芯片（AppleDCPMCDP29XX）确定探测顺序：
            // M1 Pro 原生 HDMI 仅响应 0xB7，DP/USB-C 响应 0x37
            let candidates: [UInt8] = match.isHDMIConverter
                ? [DDCProtocol.hdmiBridge7BitAddress, DDCProtocol.standard7BitAddress]
                : [DDCProtocol.standard7BitAddress, DDCProtocol.hdmiBridge7BitAddress]

            var resolvedChip: UInt8 = candidates[0]
            var brightnessReading: VCPValue?
            for candidate in candidates {
                if let reading = self.performReadVCP(
                    service: match.service,
                    chipAddress: candidate,
                    vcpCode: DDCProtocol.vcpBrightness
                ) {
                    resolvedChip = candidate
                    brightnessReading = reading
                    break
                }
            }

            let maxBrightness = max(brightnessReading?.maximum ?? 100, 1)
            self.vcpMaxValues[DDCProtocol.vcpBrightness] = maxBrightness

            var initialBrightness: Int?
            if let current = brightnessReading?.current {
                let pct = Self.normalize(current: current, max: maxBrightness)
                self.throttler.syncKnownValue(pct, for: DDCProtocol.vcpBrightness)
                initialBrightness = pct
            }

            // 若支持双向读取，继续读取对比度、音量、输入源与 RGB 增益当前硬件状态
            var initialContrast: Int?
            var initialVolume: Int?
            var initialInput: Int?
            var initialColorGain: HardwareColorGain?

            if brightnessReading != nil {
                if let contrastVal = self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: DDCProtocol.vcpContrast) {
                    let maxC = max(contrastVal.maximum, 1)
                    self.vcpMaxValues[DDCProtocol.vcpContrast] = maxC
                    let pct = Self.normalize(current: contrastVal.current, max: maxC)
                    self.throttler.syncKnownValue(pct, for: DDCProtocol.vcpContrast)
                    initialContrast = pct
                }
                if let volVal = self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: DDCProtocol.vcpVolume) {
                    let maxV = max(volVal.maximum, 1)
                    self.vcpMaxValues[DDCProtocol.vcpVolume] = maxV
                    let pct = Self.normalize(current: volVal.current, max: maxV)
                    self.throttler.syncKnownValue(pct, for: DDCProtocol.vcpVolume)
                    initialVolume = pct
                }
                if let inputVal = self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: DDCProtocol.vcpInputSource) {
                    self.vcpMaxValues[DDCProtocol.vcpInputSource] = 0 // 输入源为离散编码，不按百分比缩放
                    self.throttler.syncKnownValue(inputVal.current, for: DDCProtocol.vcpInputSource)
                    initialInput = inputVal.current
                }
                if let rVal = self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: DDCProtocol.vcpRedGain),
                   let gVal = self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: DDCProtocol.vcpGreenGain),
                   let bVal = self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: DDCProtocol.vcpBlueGain) {
                    self.vcpMaxValues[DDCProtocol.vcpRedGain] = max(rVal.maximum, 1)
                    self.vcpMaxValues[DDCProtocol.vcpGreenGain] = max(gVal.maximum, 1)
                    self.vcpMaxValues[DDCProtocol.vcpBlueGain] = max(bVal.maximum, 1)
                    let rPct = Self.normalize(current: rVal.current, max: max(rVal.maximum, 1))
                    let gPct = Self.normalize(current: gVal.current, max: max(gVal.maximum, 1))
                    let bPct = Self.normalize(current: bVal.current, max: max(bVal.maximum, 1))
                    self.throttler.syncKnownValue(rPct, for: DDCProtocol.vcpRedGain)
                    self.throttler.syncKnownValue(gPct, for: DDCProtocol.vcpGreenGain)
                    self.throttler.syncKnownValue(bPct, for: DDCProtocol.vcpBlueGain)
                    initialColorGain = HardwareColorGain(red: rPct, green: gPct, blue: bPct)
                }
            }

            let info = ExternalDisplayInfo(
                displayID: match.displayID,
                name: match.name,
                isHDMIConverter: match.isHDMIConverter,
                chipAddress: resolvedChip,
                maxHardwareBrightness: maxBrightness,
                supportsDDCRead: brightnessReading != nil,
                supportsContrast: initialContrast != nil,
                supportsVolume: initialVolume != nil,
                supportsInputSource: initialInput != nil,
                supportsColorGain: initialColorGain != nil,
                initialBrightness: initialBrightness,
                initialContrast: initialContrast,
                initialVolume: initialVolume,
                initialInputSource: initialInput,
                initialColorGain: initialColorGain
            )
            self.displayInfo = info
            completion(info)
        }
    }

    /// 异步读取指定 VCP 码当前值（对于输入源返回原始编码，其余按 0...100 归一化）
    public func readVCP(_ code: UInt8, completion: @escaping @Sendable (Int?) -> Void) {
        serialQueue.async { [weak self] in
            guard let self, let service = self.avService, let info = self.displayInfo else {
                completion(nil)
                return
            }
            guard let reading = self.performReadVCP(service: service, chipAddress: info.chipAddress, vcpCode: code) else {
                completion(nil)
                return
            }
            if code == DDCProtocol.vcpInputSource {
                completion(reading.current)
            } else {
                let maxVal = max(reading.maximum, 1)
                self.vcpMaxValues[code] = maxVal
                completion(Self.normalize(current: reading.current, max: maxVal))
            }
        }
    }

    public func readBrightness(completion: @escaping @Sendable (Int?) -> Void) {
        readVCP(DDCProtocol.vcpBrightness, completion: completion)
    }

    public func setBrightness(
        _ percent: Int,
        isTransitionStep: Bool = false,
        completion: (@Sendable (Bool, Int) -> Void)? = nil
    ) {
        submitVCPWrite(
            code: DDCProtocol.vcpBrightness,
            value: percent.clamped(to: 0...100),
            repeats: isTransitionStep ? 1 : 2,
            completion: completion
        )
    }

    public func setContrast(_ percent: Int, completion: (@Sendable (Bool, Int) -> Void)? = nil) {
        submitVCPWrite(code: DDCProtocol.vcpContrast, value: percent.clamped(to: 0...100), repeats: 2, completion: completion)
    }

    public func setVolume(_ percent: Int, completion: (@Sendable (Bool, Int) -> Void)? = nil) {
        submitVCPWrite(code: DDCProtocol.vcpVolume, value: percent.clamped(to: 0...100), repeats: 2, completion: completion)
    }

    public func setInputSource(_ rawInputCode: Int, completion: (@Sendable (Bool, Int) -> Void)? = nil) {
        submitVCPWrite(code: DDCProtocol.vcpInputSource, value: rawInputCode, repeats: 2, completion: completion)
    }

    public func setColorGain(_ gain: HardwareColorGain) {
        submitVCPWrite(code: DDCProtocol.vcpRedGain, value: gain.red, repeats: 2, completion: nil)
        submitVCPWrite(code: DDCProtocol.vcpGreenGain, value: gain.green, repeats: 2, completion: nil)
        submitVCPWrite(code: DDCProtocol.vcpBlueGain, value: gain.blue, repeats: 2, completion: nil)
    }

    public func resetWriteCache(for code: UInt8? = nil) {
        serialQueue.async { [weak self] in
            if let code {
                self?.throttler.reset(vcpCode: code)
            } else {
                self?.throttler.resetAll()
            }
        }
    }

    // MARK: - 通用多通道节流调度（仅在 serialQueue 内运行）

    private var vcpRepeats: [UInt8: Int] = [:]

    private func submitVCPWrite(
        code: UInt8,
        value: Int,
        repeats: Int,
        completion: (@Sendable (Bool, Int) -> Void)?
    ) {
        serialQueue.async { [weak self] in
            guard let self else { return }
            guard self.avService != nil, self.displayInfo != nil else {
                completion?(false, value)
                return
            }

            self.vcpRepeats[code] = max(1, repeats)
            let now = ProcessInfo.processInfo.systemUptime
            switch self.throttler.submit(vcpCode: code, targetValue: value, now: now) {
            case .skipDuplicate, .coalescedIntoPending:
                return

            case .executeNow(let targetCode, let targetVal):
                let ok = self.executeHardwareWrite(
                    vcpCode: targetCode,
                    uiValue: targetVal,
                    repeats: self.vcpRepeats[targetCode] ?? 2
                )
                completion?(ok, targetVal)

            case .scheduleTrailing(let delay):
                self.scheduleTrailingFlush(after: delay, completionForCode: code, completion: completion)
            }
        }
    }

    private func scheduleTrailingFlush(
        after delay: TimeInterval,
        completionForCode: UInt8,
        completion: (@Sendable (Bool, Int) -> Void)?
    ) {
        pendingTrailingWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            guard let next = self.throttler.popNextPending(now: now) else { return }
            let ok = self.executeHardwareWrite(
                vcpCode: next.vcpCode,
                uiValue: next.value,
                repeats: self.vcpRepeats[next.vcpCode] ?? 2
            )
            if next.vcpCode == completionForCode {
                completion?(ok, next.value)
            }
            if next.hasMorePending {
                self.scheduleTrailingFlush(
                    after: self.throttler.minimumInterval,
                    completionForCode: completionForCode,
                    completion: completion
                )
            }
        }
        pendingTrailingWorkItem = item
        serialQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func executeHardwareWrite(vcpCode: UInt8, uiValue: Int, repeats: Int) -> Bool {
        guard let service = avService, let info = displayInfo else { return false }

        let hwValue: UInt16
        if vcpCode == DDCProtocol.vcpInputSource {
            hwValue = UInt16(clamping: max(0, uiValue))
        } else {
            let maxHW = max(vcpMaxValues[vcpCode] ?? (vcpCode == DDCProtocol.vcpBrightness ? info.maxHardwareBrightness : 100), 1)
            hwValue = UInt16((Double(uiValue) * Double(maxHW) / 100.0).rounded())
        }

        let success = performWriteVCP(
            service: service,
            chipAddress: info.chipAddress,
            vcpCode: vcpCode,
            value: hwValue,
            repeats: repeats
        )
        if !success {
            throttler.reset(vcpCode: vcpCode)
            onTransportError?()
        }
        return success
    }

    private static func normalize(current: Int, max maxVal: Int) -> Int {
        Int((Double(current) * 100.0 / Double(max(maxVal, 1))).rounded()).clamped(to: 0...100)
    }

    // MARK: - 底层 I2C 与 IORegistry 扫描

    private func performWriteVCP(
        service: CFTypeRef,
        chipAddress: UInt8,
        vcpCode: UInt8,
        value: UInt16,
        repeats: Int
    ) -> Bool {
        var packet = DDCProtocol.makeSetVCPPacket(vcpCode: vcpCode, value: value)
        let writeCount = max(1, repeats)
        for idx in 0..<writeCount {
            if writeCount > 1 || idx > 0 {
                usleep(10_000)
            }
            var attemptOk = false
            for _ in 0..<3 {
                let status = packet.withUnsafeMutableBytes { ptr in
                    IOAVServiceWriteI2C(
                        service,
                        UInt32(chipAddress),
                        UInt32(DDCProtocol.hostDataAddress),
                        ptr.baseAddress,
                        UInt32(ptr.count)
                    )
                }
                if status == kIOReturnSuccess {
                    attemptOk = true
                    break
                }
                usleep(10_000)
            }
            if !attemptOk {
                return false
            }
        }
        return true
    }

    private func performReadVCP(
        service: CFTypeRef,
        chipAddress: UInt8,
        vcpCode: UInt8
    ) -> VCPValue? {
        var packet = DDCProtocol.makeGetVCPPacket(vcpCode: vcpCode)
        var reply = [UInt8](repeating: 0, count: 16)

        for _ in 0..<3 {
            usleep(10_000)
            let writeStatus = packet.withUnsafeMutableBytes { ptr in
                IOAVServiceWriteI2C(
                    service,
                    UInt32(chipAddress),
                    UInt32(DDCProtocol.hostDataAddress),
                    ptr.baseAddress,
                    UInt32(ptr.count)
                )
            }
            guard writeStatus == kIOReturnSuccess else {
                usleep(20_000)
                continue
            }

            usleep(50_000)
            let readStatus = reply.withUnsafeMutableBytes { ptr in
                IOAVServiceReadI2C(
                    service,
                    UInt32(chipAddress),
                    0,
                    ptr.baseAddress,
                    UInt32(ptr.count)
                )
            }
            if readStatus == kIOReturnSuccess,
               let parsed = DDCProtocol.parseVCPReply(reply, expectedCode: vcpCode) {
                return parsed
            }
            usleep(20_000)
        }
        return nil
    }

    private struct ServiceDiscoveryResult {
        let service: CFTypeRef
        let displayID: CGDirectDisplayID?
        let name: String
        let isHDMIConverter: Bool
    }

    private func discoverExternalAVService(fallbackDisplayName: String?) -> ServiceDiscoveryResult? {
        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        let externalDisplayID = findFirstExternalDisplayID()
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }

            let location = IORegistryEntryCreateCFProperty(
                entry,
                "Location" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String

            guard location == "External" else { continue }
            guard let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() else {
                continue
            }

            let isHDMIConverter = hasMCDPConverterAncestor(entry: entry)
            var edidName: String?
            var edidRef: Unmanaged<CFData>?
            if IOAVServiceCopyEDID(service, &edidRef) == kIOReturnSuccess,
               let data = edidRef?.takeRetainedValue() as Data? {
                edidName = DDCProtocol.parseProductName(fromEDID: data)
            }

            let resolvedName = edidName
                ?? findExternalProductNameInIORegistry()
                ?? fallbackDisplayName
                ?? ExternalDisplayInfo.unnamedDisplay

            return ServiceDiscoveryResult(
                service: service,
                displayID: externalDisplayID,
                name: resolvedName,
                isHDMIConverter: isHDMIConverter
            )
        }
        return nil
    }

    private func hasMCDPConverterAncestor(entry: io_registry_entry_t) -> Bool {
        var current = entry
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        for _ in 0..<4 {
            if let provider = IORegistryEntryCreateCFProperty(
                current,
                "EPICProviderClass" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? String,
               provider.localizedCaseInsensitiveContains("MCDP") {
                return true
            }
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            if status != KERN_SUCCESS || parent == 0 {
                break
            }
            IOObjectRelease(current)
            current = parent
        }
        return false
    }

    private func findFirstExternalDisplayID() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &displays, &count) == .success else { return nil }
        for i in 0..<Int(count) {
            let id = displays[i]
            if CGDisplayIsBuiltin(id) == 0 {
                return id
            }
        }
        return nil
    }

    private func findExternalProductNameInIORegistry() -> String? {
        guard let matching = IOServiceMatching("AppleCLCD2") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            if let attrs = IORegistryEntryCreateCFProperty(
                entry,
                "DisplayAttributes" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? NSDictionary,
               let productAttrs = attrs["ProductAttributes"] as? NSDictionary,
               let productName = productAttrs["ProductName"] as? String,
               !productName.isEmpty {
                return productName
            }
        }
        return nil
    }
}
