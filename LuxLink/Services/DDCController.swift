import CoreFoundation
import CoreGraphics
import Foundation
import IOKit
import os

#if canImport(CIOAVService)
import CIOAVService
#endif

/// 基于 Apple Silicon 私有 IOAVService 接口的外接显示器全功能 DDC/CI 控制器
/// 支持亮度(0x10)、对比度(0x12)、音量(0x62)、输入源(0x60)与 RGB 硬件增益(0x16/0x18/0x1A)
/// 全部 I2C 读写在独立串行队列中执行，共享 90ms 全局总线写入节流保护
public final class DDCController: @unchecked Sendable {
    private let serialQueue = DispatchQueue(label: "com.local.LuxLink.ddc.serial", qos: .userInitiated)
    private let generation = OSAllocatedUnfairLock(initialState: UInt64(0))

    private var displayInfo: ExternalDisplayInfo?
    private var activeRoute: ServiceDiscoveryResult?
    private var activeGeneration: UInt64?
    private var throttler = DDCMultiWriteThrottleState(minimumInterval: 0.08)
    private var vcpMaxValues: [UInt8: Int] = [:]
    private var pendingTrailingWorkItem: DispatchWorkItem?
    private var onBrightnessWriteFailure: (@Sendable () -> Void)?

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
        targetDisplayID: CGDirectDisplayID? = nil,
        brightnessOnly: Bool = false,
        fallbackDisplayName: String? = nil,
        restoringBrightness: (displayID: CGDirectDisplayID, percent: Int)? = nil,
        onBrightnessWriteFailure: (@Sendable () -> Void)? = nil,
        completion: @escaping @Sendable (ExternalDisplayInfo?) -> Void
    ) {
        let requestGeneration = nextGeneration()
        serialQueue.async { [weak self] in
            guard let self, self.isCurrent(requestGeneration) else {
                completion(nil)
                return
            }
            self.clearConnection()
            self.onBrightnessWriteFailure = onBrightnessWriteFailure

            guard let match = self.discoverExternalAVService(targetDisplayID: targetDisplayID, fallbackDisplayName: fallbackDisplayName) else {
                completion(nil)
                return
            }
            let isRouteCurrent = { self.isCurrent(requestGeneration) && match.isCurrent }

            // 根据是否经过原生 HDMI 桥接芯片（AppleDCPMCDP29XX）确定探测顺序：
            // M1 Pro 原生 HDMI 仅响应 0xB7，DP/USB-C 响应 0x37
            let candidates: [UInt8] = match.isHDMIConverter
                ? [DDCProtocol.hdmiBridge7BitAddress, DDCProtocol.standard7BitAddress]
                : [DDCProtocol.standard7BitAddress, DDCProtocol.hdmiBridge7BitAddress]

            var resolvedChip: UInt8 = candidates[0]
            var brightnessReading: VCPValue?
            var acknowledgingChip: UInt8?
            var brightnessRejected = false
            for candidate in candidates {
                guard isRouteCurrent() else {
                    completion(nil)
                    return
                }
                let probe = self.probeVCP(
                    service: match.service,
                    chipAddress: candidate,
                    vcpCode: DDCProtocol.vcpBrightness,
                    isRouteCurrent: isRouteCurrent
                )
                if case .value(let reading) = probe.reply {
                    resolvedChip = candidate
                    brightnessReading = reading
                    break
                }
                if probe.reply == .unsupported {
                    brightnessRejected = true
                } else if probe.requestAccepted, acknowledgingChip == nil {
                    acknowledgingChip = candidate
                }
            }
            if brightnessReading == nil && brightnessRejected {
                completion(nil)
                return
            }
            if brightnessReading == nil, let acknowledgingChip {
                resolvedChip = acknowledgingChip
            }

            // IOAVService can exist even when there is no reachable DDC address.
            let brightnessToRestore = restoringBrightness.flatMap { restore in
                match.displayID == restore.displayID ? restore.percent.clamped(to: 0...100) : nil
            }
            guard brightnessReading != nil || acknowledgingChip != nil || brightnessToRestore != nil else {
                completion(nil)
                return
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
            func readFeature(_ code: UInt8) -> VCPValue? {
                self.performReadVCP(service: match.service, chipAddress: resolvedChip, vcpCode: code, isRouteCurrent: isRouteCurrent)
            }

            if brightnessReading != nil && !brightnessOnly && isRouteCurrent() {
                if let contrastVal = readFeature(DDCProtocol.vcpContrast) {
                    let maxC = max(contrastVal.maximum, 1)
                    self.vcpMaxValues[DDCProtocol.vcpContrast] = maxC
                    let pct = Self.normalize(current: contrastVal.current, max: maxC)
                    self.throttler.syncKnownValue(pct, for: DDCProtocol.vcpContrast)
                    initialContrast = pct
                }
                if let volVal = readFeature(DDCProtocol.vcpVolume) {
                    let maxV = max(volVal.maximum, 1)
                    self.vcpMaxValues[DDCProtocol.vcpVolume] = maxV
                    let pct = Self.normalize(current: volVal.current, max: maxV)
                    self.throttler.syncKnownValue(pct, for: DDCProtocol.vcpVolume)
                    initialVolume = pct
                }
                if let inputVal = readFeature(DDCProtocol.vcpInputSource) {
                    self.vcpMaxValues[DDCProtocol.vcpInputSource] = 0 // 输入源为离散编码，不按百分比缩放
                    self.throttler.syncKnownValue(inputVal.current, for: DDCProtocol.vcpInputSource)
                    initialInput = inputVal.current
                }
                if let rVal = readFeature(DDCProtocol.vcpRedGain),
                   let gVal = readFeature(DDCProtocol.vcpGreenGain),
                   let bVal = readFeature(DDCProtocol.vcpBlueGain) {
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

            if let brightnessToRestore {
                let value = UInt16((Double(brightnessToRestore) * Double(maxBrightness) / 100.0).rounded())
                let writeCandidates = brightnessReading == nil
                    ? [resolvedChip] + candidates.filter { $0 != resolvedChip }
                    : [resolvedChip]
                guard let workingChip = writeCandidates.first(where: { candidate in
                    self.performWriteVCP(
                        service: match.service,
                        chipAddress: candidate,
                        vcpCode: DDCProtocol.vcpBrightness,
                        value: value,
                        repeats: 2,
                        isRouteCurrent: isRouteCurrent
                    )
                }) else {
                    completion(nil)
                    return
                }
                resolvedChip = workingChip
                initialBrightness = brightnessToRestore
                self.throttler.syncKnownValue(
                    brightnessToRestore,
                    for: DDCProtocol.vcpBrightness,
                    writtenAt: ProcessInfo.processInfo.systemUptime
                )
            }

            guard isRouteCurrent() else {
                completion(nil)
                return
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
            self.activeRoute = match
            self.activeGeneration = requestGeneration
            self.displayInfo = info
            DisplayDiagnostics.shared.record(.channel(kind: match.isHDMIConverter ? .hdmi : .displayPort, supportsRead: info.supportsDDCRead))
            completion(info)
        }
    }

    /// Invalidate queued transfers immediately, even while the driver is busy.
    public func invalidateConnection() {
        let invalidation = nextGeneration()
        serialQueue.async { [weak self] in
            guard let self, self.isCurrent(invalidation) else { return }
            self.clearConnection()
        }
    }

    private func nextGeneration() -> UInt64 {
        generation.withLock { value in
            value &+= 1
            return value
        }
    }

    private func isCurrent(_ expected: UInt64) -> Bool {
        generation.withLock { $0 == expected }
    }

    private func clearConnection() {
        pendingTrailingWorkItem?.cancel()
        pendingTrailingWorkItem = nil
        activeGeneration = nil
        activeRoute = nil
        displayInfo = nil
        onBrightnessWriteFailure = nil
        vcpMaxValues.removeAll()
        vcpRepeats.removeAll()
        throttler.resetAll()
    }

    private var isActiveRouteCurrent: Bool {
        guard let activeGeneration, isCurrent(activeGeneration) else { return false }
        return activeRoute?.isCurrent == true
    }

    /// 异步读取指定 VCP 码当前值（对于输入源返回原始编码，其余按 0...100 归一化）
    public func readVCP(_ code: UInt8, completion: @escaping @Sendable (Int?) -> Void) {
        let requestGeneration = generation.withLock { $0 }
        serialQueue.async { [weak self] in
            guard let self, self.activeGeneration == requestGeneration, self.isActiveRouteCurrent,
                  let service = self.activeRoute?.service, let info = self.displayInfo else {
                completion(nil)
                return
            }
            guard let reading = self.performReadVCP(
                service: service, chipAddress: info.chipAddress, vcpCode: code,
                isRouteCurrent: { self.isActiveRouteCurrent }
            ),
                  self.isActiveRouteCurrent else {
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
        let requestGeneration = generation.withLock { $0 }
        serialQueue.async { [weak self] in
            guard let self else { return }
            guard self.activeGeneration == requestGeneration, self.isActiveRouteCurrent else {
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
            guard let self, self.isActiveRouteCurrent else { return }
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
        guard isActiveRouteCurrent, let service = activeRoute?.service, let info = displayInfo else { return false }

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
            repeats: repeats,
            isRouteCurrent: { self.isActiveRouteCurrent }
        )
        if !success, isActiveRouteCurrent {
            throttler.reset(vcpCode: vcpCode)
            if vcpCode == DDCProtocol.vcpBrightness, let onBrightnessWriteFailure {
                clearConnection()
                onBrightnessWriteFailure()
            } else {
                onTransportError?()
            }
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
        repeats: Int,
        isRouteCurrent: () -> Bool
    ) -> Bool {
        var succeeded = false
        defer { DisplayDiagnostics.shared.record(.ddcWrite(code: vcpCode, succeeded: succeeded)) }
        var packet = DDCProtocol.makeSetVCPPacket(vcpCode: vcpCode, value: value)
        let writeCount = max(1, repeats)
        for idx in 0..<writeCount {
            if writeCount > 1 || idx > 0 {
                usleep(10_000)
            }
            var attemptOk = false
            for _ in 0..<3 {
                guard isRouteCurrent() else { return false }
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
        succeeded = true
        return true
    }

    private func performReadVCP(
        service: CFTypeRef,
        chipAddress: UInt8,
        vcpCode: UInt8,
        isRouteCurrent: () -> Bool
    ) -> VCPValue? {
        let probe = probeVCP(service: service, chipAddress: chipAddress, vcpCode: vcpCode, isRouteCurrent: isRouteCurrent)
        guard case .value(let value) = probe.reply else { return nil }
        return value
    }

    private func probeVCP(
        service: CFTypeRef,
        chipAddress: UInt8,
        vcpCode: UInt8,
        isRouteCurrent: () -> Bool
    ) -> (reply: DDCProtocol.VCPReply?, requestAccepted: Bool) {
        var packet = DDCProtocol.makeGetVCPPacket(vcpCode: vcpCode)
        var reply = [UInt8](repeating: 0, count: 16)
        var requestAccepted = false

        for _ in 0..<3 {
            usleep(10_000)
            guard isRouteCurrent() else { break }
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
            requestAccepted = true

            usleep(50_000)
            guard isRouteCurrent() else { break }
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
               let parsed = DDCProtocol.decodeVCPReply(reply, expectedCode: vcpCode) {
                let result: DisplayDiagnostics.ReadResult = parsed == .unsupported ? .unsupported : .success
                DisplayDiagnostics.shared.record(.ddcRead(code: vcpCode, result: result))
                return (parsed, true)
            }
            usleep(20_000)
        }
        DisplayDiagnostics.shared.record(.ddcRead(code: vcpCode, result: .failed))
        return (nil, requestAccepted)
    }

    private struct ServiceDiscoveryResult {
        let service: CFTypeRef
        let displayID: CGDirectDisplayID
        let displayIdentity: DDCDisplayIdentity
        let name: String
        let isHDMIConverter: Bool

        var isCurrent: Bool {
            CGDisplayIsActive(displayID) != 0 && DDCDisplayIdentity(displayID: displayID) == displayIdentity
        }
    }

    private struct ExternalProxy {
        let service: CFTypeRef?
        let identity: DDCDisplayIdentity?
        let name: String?
        let isHDMIConverter: Bool
    }

    private func discoverExternalAVService(
        targetDisplayID: CGDirectDisplayID?,
        fallbackDisplayName: String?
    ) -> ServiceDiscoveryResult? {
        guard let displayID = targetDisplayID ?? findFirstExternalDisplayID(),
              CGDisplayIsActive(displayID) != 0,
              let displays = onlineExternalDisplayIdentities(), let displayIdentity = displays[displayID] else { return nil }

        guard let matching = IOServiceMatching("DCPAVServiceProxy") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var proxies: [ExternalProxy] = []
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
            let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue()

            var edid: Data?
            var edidRef: Unmanaged<CFData>?
            if let service, IOAVServiceCopyEDID(service, &edidRef) == kIOReturnSuccess,
               let data = edidRef?.takeRetainedValue() as Data? {
                edid = data
            }

            proxies.append(ExternalProxy(
                service: service,
                identity: edid.flatMap(DDCDisplayIdentity.init(edid:)),
                name: edid.flatMap(DDCProtocol.parseProductName(fromEDID:)),
                isHDMIConverter: hasMCDPConverterAncestor(entry: entry)
            ))
        }

        guard let currentDisplays = onlineExternalDisplayIdentities(), currentDisplays == displays,
              let index = DDCDisplayMatching.proxyIndex(for: displayID, displays: displays, proxies: proxies.map(\.identity)) else {
            return nil
        }
        let proxy = proxies[index]
        guard let service = proxy.service else { return nil }
        let registryName = displays.count == 1 ? findExternalProductNameInIORegistry() : nil
        return ServiceDiscoveryResult(
            service: service,
            displayID: displayID,
            displayIdentity: displayIdentity,
            name: proxy.name ?? fallbackDisplayName ?? registryName ?? ExternalDisplayInfo.unnamedDisplay,
            isHDMIConverter: proxy.isHDMIConverter
        )
    }

    private func onlineExternalDisplayIdentities() -> [CGDirectDisplayID: DDCDisplayIdentity]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }

        // One spare slot detects a display added between the count and fetch calls.
        let capacity = count + 1
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
        guard CGGetOnlineDisplayList(capacity, &displays, &count) == .success, count < capacity else { return nil }

        let externalDisplays = displays.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }
        return Dictionary(uniqueKeysWithValues: externalDisplays.map { ($0, DDCDisplayIdentity(displayID: $0)) })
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

private extension DDCDisplayIdentity {
    init(displayID: CGDirectDisplayID) {
        self.init(vendor: CGDisplayVendorNumber(displayID), product: CGDisplayModelNumber(displayID), serial: CGDisplaySerialNumber(displayID))
    }
}
