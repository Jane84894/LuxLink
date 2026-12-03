import Foundation

/// 读取 VCP 属性返回的结果（当前值与显示器允许的最大值）
public struct VCPValue: Equatable, Sendable {
    public let current: Int
    public let maximum: Int

    public init(current: Int, maximum: Int) {
        self.current = current
        self.maximum = maximum
    }
}

/// 纯 DDC/CI 报文构造、校验和计算、回复解析与 EDID 解析工具
public enum DDCProtocol {
    public static let standard7BitAddress: UInt8 = 0x37
    public static let hdmiBridge7BitAddress: UInt8 = 0xB7
    public static let hostDataAddress: UInt8 = 0x51
    public static let displayWriteAddress: UInt8 = 0x6E
    public static let replyChecksumSeed: UInt8 = 0x50

    // VESA MCCS VCP 属性码（仅使用安全控制码，避免触发部分显示器 VCP 0xD6 固件锁死缺陷）
    public static let vcpBrightness: UInt8 = 0x10
    public static let vcpContrast: UInt8 = 0x12
    public static let vcpRedGain: UInt8 = 0x16
    public static let vcpGreenGain: UInt8 = 0x18
    public static let vcpBlueGain: UInt8 = 0x1A
    public static let vcpInputSource: UInt8 = 0x60
    public static let vcpVolume: UInt8 = 0x62

    /// 构造 Set VCP Feature 请求报文：[0x84, 0x03, vcpCode, highByte, lowByte, checksum]
    public static func makeSetVCPPacket(vcpCode: UInt8, value: UInt16) -> [UInt8] {
        let high = UInt8((value >> 8) & 0xFF)
        let low = UInt8(value & 0xFF)
        var packet: [UInt8] = [0x84, 0x03, vcpCode, high, low]
        packet.append(writeChecksum(for: packet))
        return packet
    }

    /// 构造 Get VCP Feature 请求报文：[0x82, 0x01, vcpCode, checksum]
    public static func makeGetVCPPacket(vcpCode: UInt8) -> [UInt8] {
        var packet: [UInt8] = [0x82, 0x01, vcpCode]
        packet.append(writeChecksum(for: packet))
        return packet
    }

    /// 计算 DDC/CI 下行写报文 XOR 校验和：0x6E ^ 0x51 ^ payload...
    public static func writeChecksum(for payload: [UInt8]) -> UInt8 {
        payload.reduce(displayWriteAddress ^ hostDataAddress, ^)
    }

    /// 解析 11 字节 Get VCP Feature Reply，自动拒绝空报文及不支持的 VCP（resultCode != 0）
    public static func parseVCPReply(_ bytes: [UInt8], expectedCode: UInt8) -> VCPValue? {
        guard case .value(let value) = decodeVCPReply(bytes, expectedCode: expectedCode) else { return nil }
        return value
    }

    enum VCPReply: Equatable {
        case value(VCPValue)
        case unsupported
    }

    static func decodeVCPReply(_ bytes: [UInt8], expectedCode: UInt8) -> VCPReply? {
        guard bytes.count >= 11 else { return nil }
        guard bytes[0] == displayWriteAddress else { return nil }
        let lengthByte = bytes[1]
        guard (lengthByte & 0x80) != 0, Int(lengthByte & 0x7F) >= 8 else { return nil }
        guard bytes[2] == 0x02, bytes[4] == expectedCode else { return nil }

        let expectedChecksum = bytes.prefix(10).reduce(replyChecksumSeed, ^)
        guard expectedChecksum == bytes[10] else { return nil }
        if bytes[3] == 0x01 { return .unsupported }
        guard bytes[3] == 0x00 else { return nil }

        let maxValue = (Int(bytes[6]) << 8) | Int(bytes[7])
        let currentValue = (Int(bytes[8]) << 8) | Int(bytes[9])
        return .value(VCPValue(current: currentValue, maximum: maxValue))
    }

    /// 从标准 128+ 字节 EDID 块中提取显示器名称（Descriptor Tag 0xFC）
    public static func parseProductName(fromEDID data: Data) -> String? {
        guard data.count >= 128 else { return nil }
        let bytes = [UInt8](data)
        for offset in stride(from: 54, through: 108, by: 18) {
            guard bytes[offset] == 0x00,
                  bytes[offset + 1] == 0x00,
                  bytes[offset + 2] == 0x00,
                  bytes[offset + 3] == 0xFC else {
                continue
            }
            let rawSlice = bytes[(offset + 5)..<(offset + 18)]
            if let text = String(bytes: rawSlice, encoding: .ascii)?
                .components(separatedBy: CharacterSet.newlines)
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                return text
            }
        }
        return nil
    }
}

/// 跨 VCP 码共享 I2C 总线冷却窗口（80ms~100ms）的多通道写入节流与去重状态机
public struct DDCMultiWriteThrottleState: Sendable {
    public enum Decision: Equatable, Sendable {
        case skipDuplicate
        case executeNow(vcpCode: UInt8, value: Int)
        case scheduleTrailing(delay: TimeInterval)
        case coalescedIntoPending
    }

    public struct ScheduledWrite: Equatable, Sendable {
        public let vcpCode: UInt8
        public let value: Int
        public let hasMorePending: Bool
    }

    public var minimumInterval: TimeInterval
    private var lastAttemptTime: TimeInterval?
    private var lastSubmittedValues: [UInt8: Int] = [:]
    private var pendingValues: [UInt8: Int] = [:]
    private var pendingOrder: [UInt8] = []
    private var trailingScheduled: Bool = false

    public init(minimumInterval: TimeInterval = 0.09) {
        self.minimumInterval = minimumInterval
    }

    public mutating func submit(vcpCode: UInt8, targetValue: Int, now: TimeInterval) -> Decision {
        if pendingValues[vcpCode] == nil && lastSubmittedValues[vcpCode] == targetValue {
            return .skipDuplicate
        }
        if pendingValues[vcpCode] == targetValue {
            return trailingScheduled ? .coalescedIntoPending : .skipDuplicate
        }

        if let lastTime = lastAttemptTime {
            let elapsed = now - lastTime
            if elapsed < minimumInterval {
                enqueuePending(vcpCode: vcpCode, value: targetValue)
                if trailingScheduled {
                    return .coalescedIntoPending
                }
                trailingScheduled = true
                return .scheduleTrailing(delay: max(0.005, minimumInterval - elapsed))
            }
        }

        lastAttemptTime = now
        lastSubmittedValues[vcpCode] = targetValue
        pendingValues.removeValue(forKey: vcpCode)
        pendingOrder.removeAll { $0 == vcpCode }
        return .executeNow(vcpCode: vcpCode, value: targetValue)
    }

    public mutating func popNextPending(now: TimeInterval) -> ScheduledWrite? {
        trailingScheduled = false
        while !pendingOrder.isEmpty {
            let code = pendingOrder.removeFirst()
            guard let value = pendingValues.removeValue(forKey: code) else { continue }
            guard value != lastSubmittedValues[code] else { continue }
            lastAttemptTime = now
            lastSubmittedValues[code] = value

            let hasMore = pendingOrder.contains { pendingCode in
                if let pendingVal = pendingValues[pendingCode] {
                    return pendingVal != lastSubmittedValues[pendingCode]
                }
                return false
            }
            if hasMore {
                trailingScheduled = true
            }
            return ScheduledWrite(vcpCode: code, value: value, hasMorePending: hasMore)
        }
        return nil
    }

    public mutating func syncKnownValue(_ value: Int, for vcpCode: UInt8, writtenAt: TimeInterval? = nil) {
        lastSubmittedValues[vcpCode] = value
        if let writtenAt { lastAttemptTime = writtenAt }
    }

    public mutating func reset(vcpCode: UInt8) {
        lastSubmittedValues.removeValue(forKey: vcpCode)
        pendingValues.removeValue(forKey: vcpCode)
        pendingOrder.removeAll { $0 == vcpCode }
    }

    public mutating func resetAll() {
        lastSubmittedValues.removeAll()
        pendingValues.removeAll()
        pendingOrder.removeAll()
        trailingScheduled = false
    }

    private mutating func enqueuePending(vcpCode: UInt8, value: Int) {
        pendingValues[vcpCode] = value
        if !pendingOrder.contains(vcpCode) {
            pendingOrder.append(vcpCode)
        }
    }
}
