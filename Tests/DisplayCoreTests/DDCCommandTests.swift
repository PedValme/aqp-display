@testable import aqp_display
@testable import DisplayCore
import Testing

@Test @MainActor func ddcCLIRefusesUnconfirmedWritesWithPipedStdin() {
    let cli = DDCCommandFixture()
    for args in [["ddc", "set", "odyssey", "0x60", "15"], ["input", "odyssey", "15"]] {
        #expect(throws: UsageError.self) { try cli.run(args, answer: "y") }
    }
    #expect(cli.selectedDisplays.isEmpty)
    #expect(cli.promptReads == 0)
    #expect(cli.transport.events.isEmpty)
}

@Test @MainActor func ddcCLITerminalPromptsAndDefaultsToNo() throws {
    let cli = DDCCommandFixture()
    #expect(try cli.run(["ddc", "set", "odyssey", "0x60", "15"], terminal: true) == 1)
    #expect(cli.errors == ["Write VCP 0x60 = 15 to Odyssey G93SD? [y/N]", "Cancelled."])
    #expect(cli.promptReads == 1)
    #expect(cli.selectedDisplays.isEmpty)
    #expect(cli.transport.events.isEmpty)
}

@Test @MainActor func ddcCLIAcceptsTerminalConfirmationAndPrintsReadback() throws {
    let cli = DDCCommandFixture(replies: [.success(displayPortReply)])
    #expect(try cli.run(["ddc", "set", "odyssey", "96", "0x0f"], terminal: true, answer: " YES ") == 0)
    #expect(cli.errors == ["Write VCP 0x60 = 15 to Odyssey G93SD? [y/N]"])
    #expect(cli.promptReads == 1)
    #expect(cli.selectedDisplays == [1])
    #expect(cli.output == ["Wrote VCP 0x60 = 15 to Odyssey G93SD (confirmed, current=15)."])
}

@Test @MainActor func inputCLIWithYesSkipsPromptAndReportsUnavailableReadback() throws {
    let cli = DDCCommandFixture()
    #expect(try cli.run(["input", "odyssey", "15", "--yes"]) == 0)
    #expect(cli.selectedDisplays == [1])
    #expect(cli.errors.isEmpty)
    #expect(cli.promptReads == 0)
    #expect(cli.output == ["Wrote VCP 0x60 = 15 to Odyssey G93SD (unconfirmed)."])
}

@Test @MainActor func ddcCLIReadsWithNoConfirmationAndPrintsRequestedFields() throws {
    let cli = DDCCommandFixture(replies: [.success(displayPortReply), .success(displayPortReply)])
    #expect(try cli.run(["ddc", "get", "1", "0X60"]) == 0)
    #expect(try cli.run(["input", "main"]) == 0)
    #expect(cli.output == ["current=15 max=0", "15"])
    #expect(cli.promptReads == 0)
    #expect(cli.errors.isEmpty)
}

@Test @MainActor func ddcCLIRejectsInvalidNumbersAndOptions() {
    let cli = DDCCommandFixture()
    for args in [
        ["ddc", "get", "odyssey", "0x100"],
        ["ddc", "get", "odyssey", "96", "--yes"],
        ["ddc", "set", "odyssey", "0x10", "65536", "--yes"],
        ["input", "odyssey", "-1", "--yes"],
        ["input", "odyssey", "15", "--yes", "--yes"],
    ] {
        #expect(throws: UsageError.self) { try cli.run(args) }
    }
    #expect(cli.selectedDisplays.isEmpty)
    #expect(cli.transport.events.isEmpty)
}

@Test @MainActor func ddcCLIRefusesPowerModeWritesAcrossDisplayModels() throws {
    let otherDisplay = DisplayInfo(id: 2, name: "External display", vendor: 0x1234, product: 0x5678, serial: 0,
                                   isMain: false, isBuiltin: false, currentMode: nil, modes: [])
    for display in [ddcTestDisplay(), otherDisplay] {
        let cli = DDCCommandFixture()
        do {
            _ = try cli.run(["ddc", "set", String(display.id), "0xd6", "4", "--yes"], display: display)
            Issue.record("Expected a usage error for a power mode write without --allow-power.")
        } catch let error as UsageError {
            #expect(error.message.contains("--allow-power"))
            #expect(error.message.contains("physical replug"))
        }
        #expect(cli.selectedDisplays.isEmpty)
        #expect(cli.promptReads == 0)
        #expect(cli.transport.events.isEmpty)
    }
}

@Test @MainActor func ddcCLIStillRequiresConfirmationForAllowedPowerModeWrites() throws {
    let cli = DDCCommandFixture()
    let arguments = ["ddc", "set", "odyssey", "0xd6", "4", "--allow-power"]
    #expect(throws: UsageError.self) { try cli.run(arguments) }
    #expect(try cli.run(arguments, terminal: true) == 1)
    #expect(cli.errors == ["Write VCP 0xD6 = 4 to Odyssey G93SD? [y/N]", "Cancelled."])
    #expect(cli.selectedDisplays.isEmpty)
    #expect(cli.transport.events.isEmpty)
    #expect(try cli.run(arguments, terminal: true, answer: "y") == 0)
    #expect(cli.promptReads == 2)
    #expect(cli.transport.events == [.write(DDCFrame.setRequest(0xd6, value: 4))])
}

@Test @MainActor func ddcCLIAllowsPowerModeWritesWithYesInEitherOptionOrder() throws {
    for options in [["--yes", "--allow-power"], ["--allow-power", "--yes"]] {
        let cli = DDCCommandFixture()
        #expect(try cli.run(["ddc", "set", "odyssey", "214", "4"] + options) == 0)
        #expect(cli.promptReads == 0)
        #expect(cli.errors.isEmpty)
        #expect(cli.transport.events == [.write(DDCFrame.setRequest(0xd6, value: 4))])
    }
}

@Test @MainActor func ddcCLIRejectsAllowPowerOutsideSetOptions() {
    let cli = DDCCommandFixture()
    for args in [
        ["ddc", "get", "odyssey", "0xd6", "--allow-power"],
        ["input", "odyssey", "--allow-power"],
        ["input", "odyssey", "15", "--yes", "--allow-power"],
        ["ddc", "set", "odyssey", "0xd6", "--allow-power", "4"],
        ["ddc", "set", "odyssey", "0xd6", "4", "--allow-power", "--allow-power"],
    ] {
        #expect(throws: UsageError.self) { try cli.run(args, terminal: true, answer: "y") }
    }
    #expect(cli.selectedDisplays.isEmpty)
    #expect(cli.promptReads == 0)
    #expect(cli.transport.events.isEmpty)
}

@Test @MainActor func ddcCLIAllowsOtherVCPWritesWithoutAllowPower() throws {
    let cli = DDCCommandFixture()
    #expect(try cli.run(["ddc", "set", "odyssey", "0x10", "50", "--yes"]) == 0)
    #expect(cli.transport.events == [.write(DDCFrame.setRequest(0x10, value: 50))])
}

@MainActor
private final class DDCCommandFixture {
    let transport: FakeDDCTransport
    var selectedDisplays: [UInt32] = []
    var output: [String] = []
    var errors: [String] = []
    var promptReads = 0

    init(replies: [Result<[UInt8], FakeDDCError>] = []) {
        transport = FakeDDCTransport(replies: replies)
    }

    func run(
        _ arguments: [String], terminal: Bool = false, answer: String? = nil, display: DisplayInfo = ddcTestDisplay()
    ) throws -> Int32 {
        try runDDC(arguments, displays: { [display] }, controller: { display in
            selectedDisplays.append(display.id)
            return transport.controller
        }, stdinIsTTY: terminal, readLine: {
            promptReads += 1
            return answer
        }, writeLine: { output.append($0) }, writeError: { errors.append($0) })
    }
}
