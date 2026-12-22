@testable import DisplayCore
import Testing

@Test func edidIdentityDecodesTheBaseBlockAndRejectsDamagedData() throws {
    let bytes = edid(serial: 0x12345678)
    let identity = try #require(EDIDIdentity(bytes + Array(repeating: 0, count: 128)))
    #expect(identity.vendor == 0x4c2d)
    #expect(identity.product == 0x773c)
    #expect(identity.serial == 0x12345678)
    #expect(EDIDIdentity(Array(bytes.dropLast())) == nil)

    var corrupt = bytes
    corrupt[20] ^= 1
    #expect(EDIDIdentity(corrupt) == nil)
}

@Test func ddcServiceMatchingUsesVendorProductAndNonzeroSerial() throws {
    let matching = try service(serial: 0x12345678, location: "other-port")
    let otherProduct = try service(product: 0xaabb, serial: 0x12345678)
    let otherVendor = try service(vendor: 0x10ac, serial: 0x12345678)
    let otherSerial = try service(serial: 0x87654321, location: "display-port")
    let unknownSerial = try service(serial: 0)
    let display = ddcTestDisplay(serial: 0x12345678, location: "display-port")

    let found = try DDCService.matching(
        display, in: [otherProduct, otherVendor, otherSerial, unknownSerial, matching],
        otherOnlineDisplays: [otherSerial.identity]
    )
    #expect((found as? FakeDDCTransport) === (matching.transport as? FakeDDCTransport))
    #expect(throws: DDCServiceMatchError.noMatch(display.name)) {
        try DDCService.matching(display, in: [otherProduct, otherVendor, otherSerial, unknownSerial])
    }
}

@Test(arguments: ["other-port", nil] as [String?])
func singleServiceMatchesNonDuplicateDisplayRegardlessOfLocation(location: String?) throws {
    let display = ddcTestDisplay(serial: 42, location: "display-port")
    let matching = try service(serial: 42, location: location)
    let found = try DDCService.matching(display, in: [matching])
    #expect((found as? FakeDDCTransport) === (matching.transport as? FakeDDCTransport))
}

@Test func aBrightnessWriteWithAKnownPortRejectsAServiceOnAnotherPort() throws {
    let display = ddcTestDisplay(serial: 42, location: "display-port")
    let other = try service(serial: 42, location: "other-port")
    let matching = try service(serial: 42, location: "display-port")
    #expect(throws: DDCServiceMatchError.noMatch(display.name)) {
        try DDCService.matching(display, in: [other], requireLocation: true)
    }
    let found = try DDCService.matching(display, in: [matching, other], requireLocation: true)
    #expect((found as? FakeDDCTransport) === (matching.transport as? FakeDDCTransport))
}

@Test(arguments: [0, 42] as [UInt32])
func singleZeroSerialDisplayMatchesWithoutAPort(serviceSerial: UInt32) throws {
    let display = ddcTestDisplay(serial: 0)
    let matching = try service(serial: serviceSerial)
    let found = try DDCService.matching(display, in: [matching])
    #expect((found as? FakeDDCTransport) === (matching.transport as? FakeDDCTransport))
    #expect(ddcTestDisplay(serial: 0, location: "display-port").preferenceKey == "19501-30524-0")
}

@Test func multipleServicesWithoutADisplayPortAreAmbiguous() throws {
    let display = ddcTestDisplay(serial: 0)
    let matching = try service(serial: 42)
    let other = try service(serial: 0)
    #expect(throws: DDCServiceMatchError.ambiguous(display.name)) {
        try DDCService.matching(display, in: [matching, other])
    }
    #expect(throws: DDCServiceMatchError.ambiguous(display.name)) {
        try DDCService.matching(ddcTestDisplay(serial: 42), in: [matching, matching])
    }
}

@Test func zeroSerialDisplayRejectsPeerServiceWhenOwnServiceIsMissing() throws {
    let display = ddcTestDisplay(serial: 0, location: "display-port")
    let peer = try service(serial: 1234, location: "peer-port")
    #expect(throws: DDCServiceMatchError.noMatch(display.name)) {
        try DDCService.matching(display, in: [peer], otherOnlineDisplays: [peer.identity])
    }

    let displayWithoutPort = ddcTestDisplay(serial: 0)
    #expect(throws: DDCServiceMatchError.ambiguous(displayWithoutPort.name)) {
        try DDCService.matching(displayWithoutPort, in: [peer], otherOnlineDisplays: [peer.identity])
    }
}

@Test func zeroSerialDisplayMatchesOwnPortAmongSameModelServices() throws {
    let display = ddcTestDisplay(serial: 0, location: "display-port")
    let matching = try service(serial: 0, location: "display-port")
    let peer = try service(serial: 1234, location: "peer-port")
    let services = [peer, matching]

    let found = try DDCService.matching(display, in: services, otherOnlineDisplays: [peer.identity])
    #expect((found as? FakeDDCTransport) === (matching.transport as? FakeDDCTransport))
    let foundFromServices = try DDCService.matching(display, in: services)
    #expect((foundFromServices as? FakeDDCTransport) === (matching.transport as? FakeDDCTransport))
}

@Test(arguments: [0, 12345678] as [UInt32])
func identicalDisplaysUseTheirOwnPort(serial: UInt32) throws {
    let firstLocation = try #require(DisplayLocation.controller(in: "IOService:/arm-io/dispext0@1000000/AppleCLCD2"))
    let secondLocation = try #require(DisplayLocation.controller(
        in: "IOService:/arm-io/dispext1@2000000/IOMobileFramebufferShim"
    ))
    let first = ddcTestDisplay(id: 1, serial: serial, location: firstLocation, hasDuplicateIdentity: true)
    let second = ddcTestDisplay(id: 2, serial: serial, location: secondLocation, hasDuplicateIdentity: true)
    let firstService = try service(serial: serial, location: DisplayLocation.controller(
        in: "IOService:/arm-io/dcpext0@1E00000/dispext0:dcpav-service-epic:0/DCPAVServiceProxy"
    ))
    let secondService = try service(serial: serial, location: DisplayLocation.controller(
        in: "IOService:/arm-io/dcpext1@2E00000/dispext1:dcpav-service-epic:0/DCPAVServiceProxy"
    ))
    let services = [secondService, firstService]

    #expect(first.preferenceKey.hasPrefix("19501-30524-\(serial)@"))
    #expect(first.preferenceKey != second.preferenceKey)
    let foundFirst = try DDCService.matching(first, in: services)
    let foundSecond = try DDCService.matching(second, in: services)
    #expect((foundFirst as? FakeDDCTransport) === (firstService.transport as? FakeDDCTransport))
    #expect((foundSecond as? FakeDDCTransport) === (secondService.transport as? FakeDDCTransport))
    let foundOnlyService = try DDCService.matching(first, in: [firstService])
    #expect((foundOnlyService as? FakeDDCTransport) === (firstService.transport as? FakeDDCTransport))
    #expect(throws: DDCServiceMatchError.noMatch(first.name)) {
        try DDCService.matching(first, in: [secondService])
    }

    let unknownPort = ddcTestDisplay(serial: serial, hasDuplicateIdentity: true)
    #expect(unknownPort.preferenceKey == "19501-30524-\(serial)")
    #expect(throws: DDCServiceMatchError.ambiguous(first.name)) {
        try DDCService.matching(unknownPort, in: services)
    }
    #expect(throws: DDCServiceMatchError.ambiguous(first.name)) {
        try DDCService.matching(unknownPort, in: [firstService])
    }
    #expect(throws: DDCServiceMatchError.ambiguous(first.name)) {
        try DDCService.matching(first, in: [try service(serial: serial), try service(serial: serial)])
    }
    #expect(throws: DDCServiceMatchError.ambiguous(first.name)) {
        try DDCService.matching(first, in: [firstService, firstService])
    }
}

@Test func registryPathRequiresAnUnambiguousDisplayControllerInTheServicePlane() {
    #expect(DisplayLocation.controller(in: "IOService:/arm-io/disp0@7000000/AppleCLCD2") == "disp0")
    #expect(DisplayLocation.controller(in: "IOService:/arm-io/dart-dispext0@1000000") == nil)
    #expect(DisplayLocation.controller(in: "IODeviceTree:/arm-io/dispext0@1000000") == nil)
    let conflicting = "IOService:/arm-io/dispext0@7000000/dispext1:dcpav-service-epic:0/DCPAVServiceProxy"
    #expect(DisplayLocation.controller(in: conflicting) == nil)
}

private func edid(vendor: UInt16 = 0x4c2d, product: UInt16 = 0x773c, serial: UInt32) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 128)
    bytes[1...6] = ArraySlice(repeating: 0xff, count: 6)
    bytes[8] = UInt8(vendor >> 8)
    bytes[9] = UInt8(truncatingIfNeeded: vendor)
    bytes[10] = UInt8(truncatingIfNeeded: product)
    bytes[11] = UInt8(product >> 8)
    for index in 0..<4 { bytes[12 + index] = UInt8(truncatingIfNeeded: serial >> (8 * index)) }
    bytes[127] = 0 &- bytes.prefix(127).reduce(UInt8(0), &+)
    return bytes
}

private func service(
    vendor: UInt16 = 0x4c2d, product: UInt16 = 0x773c, serial: UInt32, location: String? = nil
) throws -> DDCService {
    let identity = try #require(EDIDIdentity(edid(vendor: vendor, product: product, serial: serial)))
    return DDCService(identity: identity, transport: FakeDDCTransport(), location: location)
}

func ddcTestDisplay(
    id: UInt32 = 1, serial: UInt32 = 0, location: String? = nil, hasDuplicateIdentity: Bool = false
) -> DisplayInfo {
    DisplayInfo(id: id, name: "Odyssey G93SD", vendor: 0x4c2d, product: 0x773c, serial: serial,
                isMain: true, isBuiltin: false, currentMode: nil, modes: [], location: location,
                hasDuplicateIdentity: hasDuplicateIdentity)
}
