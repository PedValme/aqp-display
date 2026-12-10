@testable import DisplayCore
import Testing

private let getInput: [UInt8] = [0x82, 0x01, 0x60, 0xdc]
private let setDisplayPort: [UInt8] = [0x84, 0x03, 0x60, 0x00, 0x0f, 0xd7]
let displayPortReply: [UInt8] = [0x6e, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0x00, 0x00, 0x0f, 0xdb]
private let hdmiReply: [UInt8] = [0x6e, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0x00, 0x00, 0x11, 0xc5]
private let unsupportedReply: [UInt8] = [0x6e, 0x88, 0x02, 0x01, 0x60, 0x00, 0x00, 0x00, 0x00, 0x00, 0xd5]

@Test func ddcRequestsHaveKnownChecksums() {
    #expect(DDCFrame.getRequest(0x60) == getInput)
    #expect(DDCFrame.getRequest(0x10) == [0x82, 0x01, 0x10, 0xac])
    #expect(DDCFrame.setRequest(0x60, value: 15) == setDisplayPort)
    #expect(DDCFrame.setRequest(0x10, value: 0x1234) == [0x84, 0x03, 0x10, 0x12, 0x34, 0x8e])
    #expect(DDCFrame.getRequest(0xbc) == [0x82, 0x01, 0xbc, 0x00])
}

@Test func ddcReplyDecodesAllFields() throws {
    // ddcutil issue #620 records this 11-byte reply plus a trailing I2C byte.
    let brightness: [UInt8] = [0x6e, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x43, 0x83, 0xf1]
    #expect(try DDCFrame.parseReply(brightness, for: 0x10)
        == VCPReply(resultCode: 0, code: 0x10, type: 0, max: 100, current: 67))
    let wideValues: [UInt8] = [0x6e, 0x88, 0x02, 0x00, 0x60, 0x01, 0x12, 0x34, 0xab, 0xcd, 0x95]
    #expect(try DDCFrame.parseReply(wideValues, for: 0x60)
        == VCPReply(resultCode: 0, code: 0x60, type: 1, max: 0x1234, current: 0xabcd))
    #expect(try DDCFrame.parseReply(unsupportedReply, for: 0x60).resultCode == 1)
}

@Test func ddcReplyRejectsCorruptOrUnrelatedFrames() {
    #expect(throws: DDCReplyError.invalidFrame) {
        try DDCFrame.parseReply(Array(displayPortReply.dropLast()), for: 0x60)
    }
    for field in [0, 1, 2] {
        var malformed = displayPortReply
        malformed[field] ^= 1
        malformed[10] ^= 1
        #expect(throws: DDCReplyError.invalidFrame) { try DDCFrame.parseReply(malformed, for: 0x60) }
    }
    var corrupt = displayPortReply
    corrupt[9] ^= 1
    #expect(throws: DDCReplyError.invalidChecksum) { try DDCFrame.parseReply(corrupt, for: 0x60) }
    #expect(throws: DDCReplyError.unexpectedCode(expected: 0x10, actual: 0x60)) {
        try DDCFrame.parseReply(displayPortReply, for: 0x10)
    }
}

@Test func ddcGetRetriesTransportAndChecksumFailures() throws {
    let corrupt = Array(displayPortReply.dropLast()) + [0x00]
    let transport = FakeDDCTransport(replies: [.failure(.offline), .success(corrupt), .success(displayPortReply)])
    let result = try transport.controller.getVCP(0x60)
    #expect(result.current == 15)
    #expect(result.max == 0)
    #expect(transport.events == [
        .write(getInput), .wait, .read(12), .wait,
        .write(getInput), .wait, .read(12), .wait,
        .write(getInput), .wait, .read(12),
    ])
}

@Test func ddcGetStopsAfterThreeAttempts() {
    let transport = FakeDDCTransport()
    #expect(throws: FakeDDCError.offline) { try transport.controller.getVCP(0x60) }
    #expect(transport.events.filter { $0 == .write(getInput) }.count == 3)
}

@Test func ddcGetDoesNotRetryAnUnsupportedFeature() {
    let transport = FakeDDCTransport(replies: [.success(unsupportedReply)])
    #expect(throws: DDCReplyError.unsupportedFeature(0x60)) { try transport.controller.getVCP(0x60) }
    #expect(transport.events == [.write(getInput), .wait, .read(12)])
}

@Test func ddcSetReadsBackTheInputAndReportsWhetherItMatches() throws {
    let changing = FakeDDCTransport(replies: [.success(displayPortReply)])
    #expect(try changing.controller.setVCP(0x60, value: 15) == .confirmed(current: 15))
    #expect(changing.events == [.write(setDisplayPort), .wait, .write(getInput), .wait, .read(12)])

    let unchanged = FakeDDCTransport(replies: [.success(hdmiReply)])
    #expect(try unchanged.controller.setVCP(0x60, value: 15) == .unconfirmed(current: 17))

    let disconnected = FakeDDCTransport()
    #expect(try disconnected.controller.setVCP(0x60, value: 15) == .unconfirmed(current: nil))
    #expect(disconnected.events.filter { $0 == .write(setDisplayPort) }.count == 1)
}

@Test func ddcSetPropagatesAWriteFailureAndSkipsReadbackForOtherFeatures() throws {
    let unavailable = FakeDDCTransport()
    unavailable.writeError = .offline
    #expect(throws: FakeDDCError.offline) { try unavailable.controller.setVCP(0x60, value: 15) }
    #expect(unavailable.events == [.write(setDisplayPort)])

    let brightness = FakeDDCTransport()
    #expect(try brightness.controller.setVCP(0x10, value: 0x1234) == .written)
    #expect(brightness.events == [.write([0x84, 0x03, 0x10, 0x12, 0x34, 0x8e])])
}

enum FakeDDCError: Error {
    case offline
}

final class FakeDDCTransport: DDCTransport {
    enum Event: Equatable {
        case write([UInt8])
        case wait
        case read(Int)
    }

    private(set) var events: [Event] = []
    private var replies: ArraySlice<Result<[UInt8], FakeDDCError>>
    var writeError: FakeDDCError?

    init(replies: [Result<[UInt8], FakeDDCError>] = []) {
        self.replies = replies[...]
    }

    var controller: DDCController {
        DDCController(transport: self, wait: { self.events.append(.wait) })
    }

    func write(_ bytes: [UInt8]) throws {
        events.append(.write(bytes))
        if let writeError { throw writeError }
    }

    func read(count: Int) throws -> [UInt8] {
        events.append(.read(count))
        guard let reply = replies.popFirst() else { throw FakeDDCError.offline }
        return try reply.get()
    }
}
