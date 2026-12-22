import Foundation

struct EDIDIdentity: Hashable {
    let vendor: UInt32
    let product: UInt32
    let serial: UInt32

    init(vendor: UInt32, product: UInt32, serial: UInt32) {
        self.vendor = vendor
        self.product = product
        self.serial = serial
    }

    init?(_ bytes: [UInt8]) {
        guard bytes.count >= 128,
              bytes.prefix(8).elementsEqual([0x00, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x00]),
              bytes.prefix(128).reduce(UInt8(0), &+) == 0 else { return nil }

        vendor = UInt32(bytes[8]) << 8 | UInt32(bytes[9])
        product = UInt32(bytes[11]) << 8 | UInt32(bytes[10])
        serial = UInt32(bytes[15]) << 24 | UInt32(bytes[14]) << 16 | UInt32(bytes[13]) << 8 | UInt32(bytes[12])
    }
}

struct DDCService {
    let identity: EDIDIdentity
    let transport: any DDCTransport
    let location: String?

    static func matching(
        _ display: DisplayInfo, in services: [DDCService], otherOnlineDisplays: [EDIDIdentity] = [],
        requireLocation: Bool = false
    ) throws -> any DDCTransport {
        let matches = services.filter { service in
            let identity = service.identity
            return identity.vendor == display.vendor && identity.product == display.product
                && (display.serial == 0 || identity.serial == display.serial)
        }
        let hasOnlineModelPeer = display.serial == 0 && otherOnlineDisplays.contains {
            $0.vendor == display.vendor && $0.product == display.product
        }
        let requiresLocation = requireLocation || display.hasDuplicateIdentity == true || hasOnlineModelPeer || matches.count > 1
        if requiresLocation, display.location == nil {
            throw DDCServiceMatchError.ambiguous(display.name)
        }
        guard let match = matches.first else { throw DDCServiceMatchError.noMatch(display.name) }
        if !requiresLocation { return match.transport }
        if let location = display.location, !location.isEmpty {
            let atLocation = matches.filter { $0.location == location }
            if atLocation.count == 1, let match = atLocation.first { return match.transport }
        }
        if matches.count == 1 { throw DDCServiceMatchError.noMatch(display.name) }
        throw DDCServiceMatchError.ambiguous(display.name)
    }
}

enum DDCServiceMatchError: LocalizedError, Equatable {
    case noMatch(String)
    case ambiguous(String)

    var errorDescription: String? {
        switch self {
        case let .noMatch(name): "No DDC service matches \(name)."
        case let .ambiguous(name): "Cannot identify a unique DDC service for \(name)."
        }
    }
}
