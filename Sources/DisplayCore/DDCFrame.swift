import Foundation

struct VCPReply: Equatable {
    let resultCode: UInt8
    let code: UInt8
    let type: UInt8
    let max: UInt16
    let current: UInt16
}

enum DDCFrame {
    static let sourceAddress: UInt8 = 0x51
    // IOAV reads 12 bytes, including one byte past the 11-byte VCP reply.
    static let readCount = 12
    private static let replyLength = 11

    static func getRequest(_ code: UInt8) -> [UInt8] {
        request([0x01, code])
    }

    static func setRequest(_ code: UInt8, value: UInt16) -> [UInt8] {
        request([0x03, code, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)])
    }

    private static func request(_ payload: [UInt8]) -> [UInt8] {
        // The transport puts 0x6E and 0x51 on the bus separately from these bytes.
        let bytes = [0x80 | UInt8(payload.count)] + payload
        return bytes + [bytes.reduce(0x6e ^ sourceAddress, ^)]
    }

    static func parseReply(_ bytes: [UInt8], for code: UInt8) throws -> VCPReply {
        guard bytes.count >= replyLength, bytes[0] == 0x6e, bytes[1] == 0x88, bytes[2] == 0x02 else {
            throw DDCReplyError.invalidFrame
        }
        guard bytes.prefix(replyLength).reduce(0x50, ^) == 0 else {
            throw DDCReplyError.invalidChecksum
        }
        guard bytes[4] == code else { throw DDCReplyError.unexpectedCode(expected: code, actual: bytes[4]) }
        guard bytes[3] <= 0x01 else { throw DDCReplyError.invalidFrame }

        return VCPReply(resultCode: bytes[3], code: bytes[4], type: bytes[5],
                        max: UInt16(bytes[6]) << 8 | UInt16(bytes[7]),
                        current: UInt16(bytes[8]) << 8 | UInt16(bytes[9]))
    }
}

enum DDCReplyError: LocalizedError, Equatable {
    case invalidFrame
    case invalidChecksum
    case unexpectedCode(expected: UInt8, actual: UInt8)
    case unsupportedFeature(UInt8)

    var errorDescription: String? {
        switch self {
        case .invalidFrame: "Invalid DDC/CI Get VCP reply."
        case .invalidChecksum: "Invalid DDC/CI reply checksum."
        case let .unexpectedCode(expected, actual):
            String(format: "Requested VCP 0x%02X but received a reply for 0x%02X.", expected, actual)
        case let .unsupportedFeature(code):
            String(format: "The display does not support VCP 0x%02X.", code)
        }
    }
}
