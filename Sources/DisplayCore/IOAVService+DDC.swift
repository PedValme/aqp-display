import Darwin
import Foundation
import IOKit

@_weakLinked
@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ entry: io_service_t) -> Unmanaged<CFTypeRef>?

@_weakLinked
@_silgen_name("IOAVServiceCopyEDID")
private func IOAVServiceCopyEDID(_ service: CFTypeRef, _ edid: UnsafeMutablePointer<Unmanaged<CFData>?>) -> IOReturn

@_weakLinked
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chipAddress: UInt32, _ dataAddress: UInt32,
                                _ buffer: UnsafeRawPointer, _ length: UInt32) -> IOReturn

@_weakLinked
@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(_ service: CFTypeRef, _ chipAddress: UInt32, _ offset: UInt32,
                               _ buffer: UnsafeMutableRawPointer, _ length: UInt32) -> IOReturn

struct IOAVServiceTransport: DDCTransport {
    private let service: CFTypeRef
    private static let chipAddress: UInt32 = 0x37
    private static let dataAddress = UInt32(DDCFrame.sourceAddress)
    private static let hasRequiredSymbols: Bool = {
        guard let process = dlopen(nil, RTLD_LAZY) else { return false }
        defer { dlclose(process) }
        let symbols = ["IOAVServiceCreateWithService", "IOAVServiceCopyEDID", "IOAVServiceWriteI2C", "IOAVServiceReadI2C"]
        return symbols.allSatisfy { dlsym(process, $0) != nil }
    }()

    func write(_ bytes: [UInt8]) throws {
        let status = bytes.withUnsafeBytes { buffer in
            IOAVServiceWriteI2C(service, Self.chipAddress, Self.dataAddress, buffer.baseAddress!, UInt32(buffer.count))
        }
        guard status == kIOReturnSuccess else { throw IOAVError(operation: "write DDC request", status: status) }
    }

    func read(count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = bytes.withUnsafeMutableBytes { buffer in
            IOAVServiceReadI2C(service, Self.chipAddress, Self.dataAddress, buffer.baseAddress!, UInt32(buffer.count))
        }
        guard status == kIOReturnSuccess else { throw IOAVError(operation: "read DDC reply", status: status) }
        return bytes
    }

    static func matching(_ display: DisplayInfo, requireLocation: Bool = false) throws -> any DDCTransport {
        guard hasRequiredSymbols else { throw DDCUnavailableError() }
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"), &iterator)
        guard status == kIOReturnSuccess else {
            throw IOAVError(operation: "look up DDC services for \(display.name)", status: status)
        }
        defer { IOObjectRelease(iterator) }

        var services: [DDCService] = []
        while case let entry = IOIteratorNext(iterator), entry != IO_OBJECT_NULL {
            defer { IOObjectRelease(entry) }
            guard let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() else {
                continue
            }
            var copiedEDID: Unmanaged<CFData>?
            let status = IOAVServiceCopyEDID(service, &copiedEDID)
            let edid = copiedEDID?.takeRetainedValue()
            guard status == kIOReturnSuccess, let edid, let identity = EDIDIdentity(Array(edid as Data)) else {
                continue
            }
            services.append(DDCService(
                identity: identity,
                transport: IOAVServiceTransport(service: service),
                location: DisplayLocation.forAVService(entry)
            ))
        }
        // A peer can be online even when its service was skipped above.
        var otherOnlineDisplays: [EDIDIdentity] = []
        if display.serial == 0 {
            let online = try onlineDisplayIDs()
            guard online.contains(display.id) else { throw DDCServiceMatchError.noMatch(display.name) }
            otherOnlineDisplays = online.filter { $0 != display.id }.map(EDIDIdentity.init(displayID:))
        }
        return try DDCService.matching(display, in: services, otherOnlineDisplays: otherOnlineDisplays,
                                       requireLocation: requireLocation)
    }
}

private struct DDCUnavailableError: LocalizedError {
    var errorDescription: String? { "DDC is not available on this macOS version" }
}

private struct IOAVError: LocalizedError {
    let operation: String
    let status: IOReturn

    var errorDescription: String? {
        "Could not \(operation) (IOKit error \(String(format: "0x%08X", UInt32(bitPattern: status))))."
    }
}
