import Foundation

struct DDCDisplayIdentity: Equatable {
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32?

    init(vendor: UInt32, product: UInt32, serial: UInt32?) {
        self.vendor = vendor
        self.product = product
        self.serial = serial.flatMap { $0 == 0 || $0 == .max ? nil : $0 }
    }

    init?(edid: Data) {
        let bytes = Array(edid.prefix(128))
        guard bytes.count == 128,
              bytes.prefix(8).elementsEqual([0, 255, 255, 255, 255, 255, 255, 0]),
              bytes.reduce(UInt8(0), &+) == 0 else { return nil }

        let vendor = (UInt32(bytes[8]) << 8) | UInt32(bytes[9])
        let product = UInt32(bytes[10]) | (UInt32(bytes[11]) << 8)
        let serial = UInt32(bytes[12]) | (UInt32(bytes[13]) << 8) | (UInt32(bytes[14]) << 16) | (UInt32(bytes[15]) << 24)
        self.init(vendor: vendor, product: product, serial: serial)
        guard hasKnownModel else { return nil }
    }

    var hasKnownModel: Bool {
        vendor != 0 && vendor <= 0x7FFF && product <= 0xFFFF
    }

    func hasSameModel(as other: Self) -> Bool {
        hasKnownModel && other.hasKnownModel && vendor == other.vendor && product == other.product
    }
}

enum DDCDisplayMatching {
    static func proxyIndex(
        for targetID: UInt32,
        displays: [UInt32: DDCDisplayIdentity],
        proxies: [DDCDisplayIdentity?]
    ) -> Int? {
        guard let target = displays[targetID] else { return nil }

        // A missing identity is usable only when there is exactly one possible route.
        if displays.count == 1, proxies.count == 1,
           !target.hasKnownModel || proxies[0] == nil {
            return 0
        }

        let sameModelDisplays = displays.values.filter { $0.hasSameModel(as: target) }
        let sameModelProxies = proxies.indices.filter { proxies[$0]?.hasSameModel(as: target) == true }

        if let serial = target.serial {
            let exactProxies = sameModelProxies.filter { proxies[$0]?.serial == serial }
            let compatibleDisplays = sameModelDisplays.filter { $0.serial == nil || $0.serial == serial }
            if exactProxies.count == 1, compatibleDisplays.count == 1 {
                return exactProxies.first
            }
        }

        guard sameModelDisplays.count == 1, sameModelProxies.count == 1,
              let index = sameModelProxies.first, let proxy = proxies[index],
              target.serial == nil || proxy.serial == nil else { return nil }
        return index
    }
}
