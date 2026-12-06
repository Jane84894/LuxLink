import Darwin
import Foundation
import Observation

/// Local, opt-in power control. No screen capture or change to WLED presets/brightness.
@MainActor @Observable
final class WLEDDisplayPower {
    enum Status: Equatable { case idle, sending, reachable, applied(Bool), failed }
    enum ControlError: Error { case invalidAddress, invalidResponse, networkNotLocal }

    var address: String {
        didSet {
            defaults.set(address, forKey: Self.addressKey)
            if address != oldValue {
                setEnabled(false, currentPower: nil)
                colorTask?.cancel()
                colorTask = nil
                colorSegments = []
                colorValue = nil
                colorStatus = .idle
                mixedColor = false
                requestedColor = nil
            }
        }
    }
    private(set) var enabled: Bool
    private(set) var status = Status.idle
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let load: (URLRequest) async throws -> (Data, URLResponse)
    @ObservationIgnored private let wakeRetryDelays: [UInt64]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pendingPower: Bool?
    static let addressKey = "wledDisplayPowerAddress"
    static let enabledKey = "wledDisplayPowerEnabled"

    enum ColorStatus { case idle, loading, ready, writing, unsupported, failed }
    struct ColorSegment: Equatable {
        let id: Int
        let current: Int
        var usesKelvin: Bool { current > 255 }
        var relative: Int {
            usesKelvin ? min(255, max(0, Int((Double(current - 1900) * 255 / 8191).rounded()))) : current
        }
    }
    private(set) var colorStatus = ColorStatus.idle
    private(set) var colorValue: Int?
    private(set) var mixedColor = false
    @ObservationIgnored private var colorSegments: [ColorSegment] = []
    @ObservationIgnored private var colorTask: Task<Void, Never>?
    @ObservationIgnored private var requestedColor: Int?

    init(defaults: UserDefaults = .standard,
         wakeRetryDelays: [UInt64] = [1, 3],
         load: ((URLRequest) async throws -> (Data, URLResponse))? = nil) {
        self.defaults = defaults
        self.address = defaults.string(forKey: Self.addressKey) ?? ""
        self.enabled = defaults.bool(forKey: Self.enabledKey)
        self.wakeRetryDelays = wakeRetryDelays
        if let load {
            self.load = load
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.connectionProxyDictionary = [:]
            config.urlCache = nil
            config.timeoutIntervalForRequest = 2
            config.timeoutIntervalForResource = 3
            let session = URLSession(configuration: config, delegate: NoWLEDRedirects(), delegateQueue: nil)
            self.load = { request in
                guard let host = request.url?.host, Self.isOnLocalSubnet(host) else {
                    throw ControlError.networkNotLocal
                }
                return try await session.data(for: request)
            }
        }
    }

    var addressIsValid: Bool { Self.localEndpoint(address) != nil }

    nonisolated static func localEndpoint(_ text: String) -> URL? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = raw.split(separator: ".", omittingEmptySubsequences: false)
        let octets = pieces.compactMap { UInt8($0) }
        guard pieces.count == 4, octets.count == 4,
              zip(pieces, octets).allSatisfy({ String($0.1) == String($0.0) }),
              octets[0] == 10 ||
                  (octets[0] == 172 && (16...31).contains(octets[1])) ||
                  (octets[0] == 192 && octets[1] == 168) else { return nil }
        return URL(string: "http://\(raw)/json")
    }

    /// Skip routing to other networks (including VPN point-to-point interfaces).
    nonisolated private static func isOnLocalSubnet(_ target: String) -> Bool {
        var address = in_addr()
        guard inet_pton(AF_INET, target, &address) == 1 else { return false }
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return false }
        defer { freeifaddrs(first) }
        var node: UnsafeMutablePointer<ifaddrs>? = first
        while let current = node {
            let item = current.pointee
            node = item.ifa_next
            let flags = item.ifa_flags
            guard flags & UInt32(IFF_UP) != 0,
                  flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  let local = item.ifa_addr, local.pointee.sa_family == sa_family_t(AF_INET),
                  let mask = item.ifa_netmask, mask.pointee.sa_family == sa_family_t(AF_INET)
            else { continue }
            let localBits = UnsafeRawPointer(local).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            let maskBits = UnsafeRawPointer(mask).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr
            let targetBits = address.s_addr
            if maskBits != 0 && localBits != targetBits &&
                (localBits & maskBits) == (targetBits & maskBits) { return true }
        }
        return false
    }

    nonisolated static func request(address: String, power: Bool?) throws -> URLRequest {
        guard let url = localEndpoint(address) else { throw ControlError.invalidAddress }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        if let power {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["on": power])
        }
        return request
    }

    nonisolated static func parseColorSegments(_ data: Data) throws -> [ColorSegment] {
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = result["info"] as? [String: Any],
              (info["brand"] as? String)?.lowercased() == "wled",
              let leds = info["leds"] as? [String: Any],
              let caps = leds["seglc"] as? [Int],
              let state = result["state"] as? [String: Any],
              let segments = state["seg"] as? [[String: Any]] else { throw ControlError.invalidResponse }
        return segments.compactMap { segment in
            guard let id = segment["id"] as? Int, caps.indices.contains(id), caps[id] & 4 != 0,
                  let value = segment["cct"] as? Int,
                  (0...255).contains(value) || (1000...20000).contains(value)
            else { return nil }
            return ColorSegment(id: id, current: value)
        }
    }

    nonisolated static func colorRequest(address: String, value: Int, segments: [ColorSegment]) throws -> URLRequest {
        var request = try Self.request(address: address, power: nil)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let level = min(255, max(0, value))
        let values = segments.map { segment in
            ["id": segment.id, "cct": segment.usesKelvin ? 1900 + Int((Double(level) * 8191 / 255).rounded()) : level]
        }
        let payload: [String: Any] = ["seg": values, "udpn": ["nn": true]]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        return request
    }

    func refreshColor() async {
        guard colorTask == nil, colorStatus != .loading,
              let request = try? Self.request(address: address, power: nil) else { return }
        let host = address
        colorStatus = .loading
        do {
            let (data, response) = try await load(request)
            try Task.checkCancellation()
            guard address == host else { return }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else { throw ControlError.invalidResponse }
            colorSegments = try Self.parseColorSegments(data)
            colorValue = colorSegments.first?.relative
            mixedColor = Set(colorSegments.map(\.relative)).count > 1
            colorStatus = colorValue == nil ? .unsupported : .ready
        } catch {
            guard address == host else { return }
            colorStatus = Task.isCancelled ? .idle : .failed
        }
    }

    func setColor(_ value: Int) {
        guard !colorSegments.isEmpty, colorStatus != .loading else { return }
        let level = min(255, max(0, value))
        colorValue = level
        mixedColor = false
        requestedColor = level
        guard colorTask == nil else { return }
        colorStatus = .writing
        let host = address
        colorTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled { self.colorTask = nil }
            }
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(140))
                    guard let target = self.requestedColor else { break }
                    self.requestedColor = nil
                    let request = try Self.colorRequest(address: host, value: target, segments: self.colorSegments)
                    let (data, response) = try await self.load(request)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                          body["success"] as? Bool == true
                    else { throw ControlError.invalidResponse }
                    if self.requestedColor == nil {
                        self.colorStatus = .ready
                        return
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    self.requestedColor = nil
                    self.colorStatus = .failed
                    return
                }
            }
        }
    }

    func setEnabled(_ value: Bool, currentPower: Bool?) {
        guard !value || addressIsValid else { return }
        enabled = value
        defaults.set(value, forKey: Self.enabledKey)
        cancel()
        if value, let currentPower { screenChanged(isOn: currentPower) }
    }

    func checkConnection() { submit(power: nil) }

    func screenChanged(isOn: Bool) {
        guard enabled, addressIsValid, pendingPower != isOn else { return }
        submit(power: isOn)
    }

    private func cancel() {
        task?.cancel()
        task = nil
        pendingPower = nil
        status = .idle
    }

    private func submit(power: Bool?) {
        guard let request = try? Self.request(address: address, power: power) else { return }
        if power == nil && pendingPower != nil { return }
        cancel()
        pendingPower = power
        status = .sending
        let load = self.load
        let delays: [UInt64] = [0] + (power == true ? wakeRetryDelays : [])
        task = Task { [weak self] in
            for delay in delays {
                do {
                    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
                    try Task.checkCancellation()
                    let (data, response) = try await load(request)
                    try Task.checkCancellation()
                    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                          let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        throw ControlError.invalidResponse
                    }
                    if let power {
                        guard body["success"] as? Bool == true else { throw ControlError.invalidResponse }
                        self?.status = .applied(power)
                    } else {
                        guard let info = body["info"] as? [String: Any],
                              (info["brand"] as? String)?.lowercased() == "wled" else {
                            throw ControlError.invalidResponse
                        }
                        self?.status = .reachable
                    }
                    self?.pendingPower = nil
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                }
            }
            guard !Task.isCancelled else { return }
            self?.status = .failed
            self?.pendingPower = nil
        }
    }
}

private final class NoWLEDRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
