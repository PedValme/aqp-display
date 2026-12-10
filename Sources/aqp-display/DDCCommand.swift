import DisplayCore
import Foundation

private struct DDCRequest {
    let display: String
    let code: UInt8
    let value: UInt16?
    let yes: Bool
    let allowPower: Bool
    let input: Bool

    init(_ arguments: [String]) throws {
        let syntax = UsageError(message: "Use 'ddc get <display> <vcp>', "
                                + "'ddc set <display> <vcp> <value> [--yes] [--allow-power]', "
                                + "or 'input <display> [<value> [--yes]]'. See --help.")
        input = arguments.first == "input"
        var parameters = arguments.dropFirst(input ? 1 : 2)
        guard let display = parameters.popFirst(), !display.isEmpty, !display.hasPrefix("-") else { throw syntax }
        self.display = display

        let set: Bool
        if input {
            code = DDCController.inputCode
            set = !parameters.isEmpty
        } else {
            switch arguments[1] {
            case "get": set = false
            case "set": set = true
            default: throw syntax
            }
            guard let argument = parameters.popFirst() else { throw syntax }
            code = try Self.number(argument, as: UInt8.self, label: "VCP code")
        }

        if set {
            guard let argument = parameters.popFirst() else { throw syntax }
            value = try Self.number(argument, as: UInt16.self, label: "VCP value")
            let options = Set(parameters)
            let allowedOptions: Set<String> = input ? ["--yes"] : ["--yes", "--allow-power"]
            guard options.count == parameters.count, options.isSubset(of: allowedOptions) else { throw syntax }
            yes = options.contains("--yes")
            allowPower = options.contains("--allow-power")
        } else {
            guard parameters.isEmpty else { throw syntax }
            value = nil
            yes = false
            allowPower = false
        }
    }

    private static func number<T: FixedWidthInteger & UnsignedInteger>(_ argument: String, as: T.Type,
                                                                      label: String) throws -> T {
        let hex = argument.lowercased().hasPrefix("0x")
        let digits = hex ? argument.dropFirst(2) : argument[...]
        guard let number = T(digits, radix: hex ? 16 : 10) else {
            throw UsageError(message: "Invalid \(label) ‘\(argument)’. Use a decimal or hex integer from 0 to \(T.max).")
        }
        return number
    }
}

@MainActor
func runDDC(
    _ arguments: [String],
    displays: () throws -> [DisplayInfo],
    controller: (DisplayInfo) throws -> DDCController,
    stdinIsTTY: Bool,
    readLine: () -> String?,
    writeLine: (String) -> Void,
    writeError: (String) -> Void
) throws -> Int32 {
    let request = try DDCRequest(arguments)
    if request.value != nil, request.code == 0xd6, !request.allowPower {
        throw UsageError(message: "VCP power mode writes (0xD6) require --allow-power. "
                         + "Some monitor and adapter pairs need a physical replug to recover from DDC power-off.")
    }
    if request.value != nil, !request.yes, !stdinIsTTY {
        throw UsageError(message: "DDC writes require --yes when stdin is not a terminal.")
    }
    let display = try selectDisplay(request.display, from: displays())
    guard let value = request.value else {
        let result = try controller(display).getVCP(request.code)
        writeLine(request.input ? "\(result.current)" : "current=\(result.current) max=\(result.max)")
        return 0
    }

    let code = String(format: "0x%02X", request.code)
    if !request.yes {
        writeError("Write VCP \(code) = \(value) to \(display.name)? [y/N]")
        let answer = readLine()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard answer == "y" || answer == "yes" else {
            writeError("Cancelled.")
            return 1
        }
    }

    let written = "Wrote VCP \(code) = \(value) to \(display.name)"
    switch try controller(display).setVCP(request.code, value: value) {
    case .written:
        writeLine("\(written).")
    case let .confirmed(current):
        writeLine("\(written) (confirmed, current=\(current)).")
    case let .unconfirmed(current):
        let readback = current.map { ", current=\($0)" } ?? ""
        writeLine("\(written) (unconfirmed\(readback)).")
    }
    return 0
}
