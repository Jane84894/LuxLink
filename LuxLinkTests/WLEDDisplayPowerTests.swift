import Foundation
import Testing
@testable import LuxLinkCore

struct WLEDDisplayPowerTests {
    @Test func acceptsOnlyCanonicalPrivateIPv4() {
        for host in ["10.0.0.4", "172.16.0.9", "172.31.0.22", " 192.168.1.6 "] {
            #expect(WLEDDisplayPower.localEndpoint(host)?.path == "/json")
        }
        for host in ["127.0.0.1", "172.32.0.1", "8.8.8.8", "192.168.1.02", "192.168.1.2:80",
                     "192.168.1.2/test", "http://192.168.1.2", "192.168.1.999", "wled.local"] {
            #expect(WLEDDisplayPower.localEndpoint(host) == nil)
        }
    }

    @Test func writesOnlyPowerAndKeepsConnectivityCheckReadOnly() throws {
        let host = "192.168.1.6"
        let probe = try WLEDDisplayPower.request(address: host, power: nil)
        #expect(probe.httpMethod == "GET")
        #expect(probe.httpBody == nil)
        for power in [false, true] {
            let request = try WLEDDisplayPower.request(address: host, power: power)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            let body = try #require(request.httpBody)
            #expect(try JSONDecoder().decode([String: Bool].self, from: body) == ["on": power])
        }
    }

    @Test func colorRequestTargetsOnlyCCTSegments() throws {
        let body = Data(#"{"info":{"brand":"WLED","leds":{"seglc":[6,1,6]}},"state":{"seg":[{"id":0,"cct":175},{"id":1,"cct":1},{"id":2,"cct":3000}]}}"#.utf8)
        let segments = try WLEDDisplayPower.parseColorSegments(body)
        #expect(segments.map(\.id) == [0, 2])
        let request = try WLEDDisplayPower.colorRequest(address: "192.168.1.6", value: 255, segments: segments)
        let data = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["seg"] as? [[String: Int]] == [["id": 0, "cct": 255], ["id": 2, "cct": 10091]])
        #expect(json["on"] == nil && json["bri"] == nil && json["ps"] == nil)
    }

    @Test func menuBarColorControlIsSelectableWithoutChangingExistingLayout() {
        var config = MenuBarConfiguration.preset(.simplified)
        let existing = config.visibleComponentIDs()
        #expect(!config.isVisible(.wledColorTemperature))
        config.setVisible(true, for: .wledColorTemperature)
        #expect(config.visibleComponentIDs() == existing + [.wledColorTemperature])
    }

    @MainActor @Test func displayTransitionsAreOptInAndConfirmResponses() async throws {
        let name = "wled-test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var requests: [URLRequest] = []
        let control = WLEDDisplayPower(defaults: defaults, wakeRetryDelays: []) { request in
            requests.append(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                           headerFields: nil)!
            let body = request.httpMethod == "GET"
                ? #"{"info":{"brand":"WLED"}}"# : #"{"success":true}"#
            return (Data(body.utf8), response)
        }

        control.address = "192.168.1.3"
        control.screenChanged(isOn: true)
        #expect(control.status == .idle)
        #expect(requests.isEmpty)
        control.checkConnection()
        try await waitUntilSettled(control)
        #expect(control.status == .reachable)
        control.setEnabled(true, currentPower: nil)
        control.screenChanged(isOn: true)
        try await waitUntilSettled(control)
        #expect(control.status == .applied(true))
        control.screenChanged(isOn: false)
        try await waitUntilSettled(control)
        #expect(control.status == .applied(false))
        #expect(requests.map(\.httpMethod) == ["GET", "POST", "POST"])
        control.address = "192.168.1.4"
        #expect(!control.enabled)
        #expect(!defaults.bool(forKey: WLEDDisplayPower.enabledKey))
    }

    @MainActor private func waitUntilSettled(_ control: WLEDDisplayPower) async throws {
        for _ in 0..<100 where control.status == .sending {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(control.status != .sending)
    }
}
