import Foundation

public protocol DDCTransport {
    /// Writes the DDC/CI request bytes after the source address.
    func write(_ bytes: [UInt8]) throws
    func read(count: Int) throws -> [UInt8]
}

public enum DDCSetResult: Equatable {
    case written
    case confirmed(current: UInt16)
    case unconfirmed(current: UInt16?)
}

public struct DDCController {
    public static let inputCode: UInt8 = 0x60

    private let transport: any DDCTransport
    private let wait: () -> Void

    public init(display: DisplayInfo) throws {
        self.init(transport: try IOAVServiceTransport.matching(display))
    }

    init(transport: any DDCTransport, wait: @escaping () -> Void = { Thread.sleep(forTimeInterval: 0.05) }) {
        self.transport = transport
        self.wait = wait
    }

    public func getVCP(_ code: UInt8) throws -> (current: UInt16, max: UInt16) {
        let reply = try getReply(code)
        guard reply.resultCode == 0 else { throw DDCReplyError.unsupportedFeature(code) }
        return (reply.current, reply.max)
    }

    public func setVCP(_ code: UInt8, value: UInt16) throws -> DDCSetResult {
        try transport.write(DDCFrame.setRequest(code, value: value))
        guard code == Self.inputCode else { return .written }

        wait()
        let current = (try? getVCP(code))?.current
        if current == value { return .confirmed(current: value) }
        return .unconfirmed(current: current)
    }

    private func getReply(_ code: UInt8) throws -> VCPReply {
        let request = DDCFrame.getRequest(code)

        func attempt() throws -> VCPReply {
            try transport.write(request)
            wait()
            let bytes = try transport.read(count: DDCFrame.readCount)
            return try DDCFrame.parseReply(bytes, for: code)
        }

        for _ in 1..<3 {
            do { return try attempt() }
            catch { wait() }
        }
        return try attempt()
    }
}
