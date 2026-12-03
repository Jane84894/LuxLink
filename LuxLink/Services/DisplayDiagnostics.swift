import Foundation

/// A per-process diagnostic history. Entries carry only typed operational data.
final class DisplayDiagnostics: @unchecked Sendable {
    static let shared = DisplayDiagnostics()

    enum ReadResult: String, Sendable {
        case success, unsupported, failed
    }

    enum ProbeResult: String, Sendable {
        case hardware, software, unavailable
        case timedOut = "timed out"
    }

    enum ReconnectReason: String, Sendable {
        case manual, wake
        case topologyChange = "topology change"
        case transportError = "transport error"
    }

    enum ChannelKind: String, Sendable {
        case hdmi = "HDMI"
        case displayPort = "DisplayPort / USB-C"
    }

    enum Event: Equatable, Sendable {
        case ddcRead(code: UInt8, result: ReadResult)
        case ddcWrite(code: UInt8, succeeded: Bool)
        case reconnect(reason: ReconnectReason)
        case probe(result: ProbeResult)
        case channel(kind: ChannelKind, supportsRead: Bool)
        case softwareFallback(active: Bool)

        fileprivate var isDDCTraffic: Bool {
            switch self {
            case .ddcRead, .ddcWrite: return true
            case .reconnect, .probe, .channel, .softwareFallback: return false
            }
        }

        fileprivate var reportLine: String {
            switch self {
            case let .ddcRead(code, result):
                let feature = String(format: "0x%02X", Int(code))
                return "DDC read \(feature): \(result.rawValue)"
            case let .ddcWrite(code, succeeded):
                let feature = String(format: "0x%02X", Int(code))
                return "DDC write \(feature): \(succeeded ? "succeeded" : "failed")"
            case let .reconnect(reason):
                return "Reconnect: \(reason.rawValue)"
            case let .probe(result):
                return "Display probe: \(result.rawValue)"
            case let .channel(kind, supportsRead):
                return "DDC channel: \(kind.rawValue) (\(supportsRead ? "read/write" : "write-only"))"
            case let .softwareFallback(active):
                return "Software dimming fallback: \(active ? "enabled" : "disabled")"
            }
        }
    }

    private struct Entry {
        let event: Event
        let uptime: TimeInterval
        let sequence: UInt64
    }

    private let lock = NSLock()
    private let uptime: @Sendable () -> TimeInterval
    private var ddcEntries: [Entry] = []
    private var lifecycleEntries: [Entry] = []
    private var nextSequence: UInt64 = 0
    private let ddcLimit: Int
    private let lifecycleLimit: Int

    init(
        ddcLimit: Int = 32,
        lifecycleLimit: Int = 24,
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.ddcLimit = max(1, ddcLimit)
        self.lifecycleLimit = max(1, lifecycleLimit)
        self.uptime = uptime
    }

    func record(_ event: Event) {
        lock.withLock {
            let entry = Entry(event: event, uptime: uptime(), sequence: nextSequence)
            nextSequence += 1
            if event.isDDCTraffic {
                if ddcEntries.count == ddcLimit { ddcEntries.removeFirst() }
                ddcEntries.append(entry)
            } else {
                // A single brightness ramp must not erase the last wake or fallback.
                if lifecycleEntries.count == lifecycleLimit { lifecycleEntries.removeFirst() }
                lifecycleEntries.append(entry)
            }
        }
    }

    var events: [Event] { snapshot().map(\.event) }

    func report() -> String {
        let entries = snapshot()
        let now = uptime()
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let header = [
            "LuxLink display diagnostics",
            "LuxLink \(version) | macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        ]
        let lines = entries.map { entry in
            let secondsAgo = Int(max(0, now - entry.uptime))
            return "\(secondsAgo)s ago | \(entry.event.reportLine)"
        }
        return (header + (lines.isEmpty ? ["No recent display events."] : lines)).joined(separator: "\n")
    }

    private func snapshot() -> [Entry] {
        let entries = lock.withLock { ddcEntries + lifecycleEntries }
        return entries.sorted { $0.sequence < $1.sequence }
    }
}
