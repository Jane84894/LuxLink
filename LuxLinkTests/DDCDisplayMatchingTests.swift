import Foundation
import Testing
@testable import LuxLinkCore

@Suite("DDC routes are matched to their physical displays")
struct DDCDisplayMatchingTests {
    private func identity(_ serial: UInt32?, product: UInt32 = 0x4321) -> DDCDisplayIdentity {
        DDCDisplayIdentity(vendor: 0x10AC, product: product, serial: serial)
    }

    @Test("EDID vendor, product and serial use their specified byte orders")
    func edidByteOrder() {
        var edid = [UInt8](repeating: 0, count: 128)
        edid.replaceSubrange(0..<16, with: [0, 255, 255, 255, 255, 255, 255, 0, 0x10, 0xAC, 0x21, 0x43, 0x78, 0x56, 0x34, 0x12])
        edid[127] = 0 &- edid.prefix(127).reduce(UInt8(0), &+)
        #expect(DDCDisplayIdentity(edid: Data(edid)) == identity(0x12345678))
        edid[127] &+= 1
        #expect(DDCDisplayIdentity(edid: Data(edid)) == nil)
    }

    @Test("Identical models with distinct serials resolve independently of service order")
    func resolvesUsingSerial() {
        let displays = [UInt32(10): identity(1), 20: identity(2)]
        let proxies: [DDCDisplayIdentity?] = [identity(2), identity(1)]
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: displays, proxies: proxies) == 1)
        #expect(DDCDisplayMatching.proxyIndex(for: 20, displays: displays, proxies: proxies) == 0)
    }

    @Test("A unique model can resolve without a serial, and a conflicting serial blocks writes")
    func resolvesUsingUniqueModelOnly() {
        let displays = [UInt32(10): identity(1), 20: identity(2, product: 5)]
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: displays, proxies: [identity(nil), nil]) == 0)
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: displays, proxies: [identity(5), nil]) == nil)
    }

    @Test("Repeated serials or missing serials for identical models stay in software mode")
    func rejectsAmbiguousRoutes() {
        let displays = [UInt32(10): identity(1), 20: identity(2)]
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: displays, proxies: [identity(nil), identity(nil)]) == nil)
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: displays, proxies: [identity(1), identity(1)]) == nil)
        let duplicateDisplays = [UInt32(10): identity(1), 20: identity(1)]
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: duplicateDisplays, proxies: [identity(1), nil]) == nil)
    }

    @Test("Unidentified proxies are only selectable with one active route and one physical display")
    func preservesSingleDisplayFallback() {
        let display = [UInt32(10): identity(1)]
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: display, proxies: [nil]) == 0)
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: display, proxies: [nil, nil]) == nil)
        #expect(DDCDisplayMatching.proxyIndex(for: 20, displays: display, proxies: [nil]) == nil)
        let unknownDisplay = DDCDisplayIdentity(vendor: 0, product: 0, serial: nil)
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: [10: unknownDisplay], proxies: [identity(1)]) == 0)
        #expect(DDCDisplayMatching.proxyIndex(for: 10, displays: [10: unknownDisplay, 20: identity(2)], proxies: [identity(1)]) == nil)
    }
}
