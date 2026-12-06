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
