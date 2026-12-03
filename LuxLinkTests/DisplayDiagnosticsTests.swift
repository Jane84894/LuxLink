import Foundation
import Testing
@testable import LuxLinkCore

@Suite("Display diagnostic reports")
struct DisplayDiagnosticsTests {
    @Test func recentDDCTrafficDoesNotEvictWakeAndFallbackEvents() {
        let diagnostics = DisplayDiagnostics(ddcLimit: 2, lifecycleLimit: 3)
        diagnostics.record(.reconnect(reason: .topologyChange))
        diagnostics.record(.reconnect(reason: .wake))
        diagnostics.record(.probe(result: .timedOut))
        diagnostics.record(.softwareFallback(active: true))
        diagnostics.record(.ddcRead(code: 0x12, result: .unsupported))
        diagnostics.record(.ddcRead(code: 0x10, result: .failed))
        diagnostics.record(.ddcWrite(code: 0x10, succeeded: false))

        #expect(diagnostics.events == [
            .reconnect(reason: .wake),
            .probe(result: .timedOut),
            .softwareFallback(active: true),
            .ddcRead(code: 0x10, result: .failed),
            .ddcWrite(code: 0x10, succeeded: false)
        ])
    }

    @Test func reportUsesOnlyTypedEventsAndRelativeTime() {
        let diagnostics = DisplayDiagnostics(uptime: { 1234 })
        diagnostics.record(.reconnect(reason: .wake))
        diagnostics.record(.channel(kind: .hdmi, supportsRead: false))
        diagnostics.record(.ddcRead(code: 0x12, result: .unsupported))
        diagnostics.record(.ddcWrite(code: 0x10, succeeded: true))

        let report = diagnostics.report()
        #expect(report.contains("LuxLink display diagnostics"))
        #expect(report.contains("0s ago | Reconnect: wake"))
        #expect(report.contains("0s ago | DDC channel: HDMI (write-only)"))
        #expect(report.contains("0s ago | DDC read 0x12: unsupported"))
        #expect(report.contains("0s ago | DDC write 0x10: succeeded"))
        #expect(!report.contains("1234"))
    }

    @Test func recordsFromConcurrentDDCQueuesStayWithinCapacity() {
        let diagnostics = DisplayDiagnostics(ddcLimit: 8, lifecycleLimit: 8)
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            diagnostics.record(.ddcRead(code: UInt8(index), result: .success))
            diagnostics.record(.softwareFallback(active: index.isMultiple(of: 2)))
            _ = diagnostics.report()
        }

        #expect(diagnostics.events.count == 16)
    }
}
