import CoreGraphics

public enum DDCBrightness {
    private static let code: UInt8 = 0x10

    public static func read(_ display: DisplayInfo) -> Result<BrightnessReading, BrightnessReadFailure> {
        readReply { try controller(for: display, writing: false).getVCP(code) }
    }

    static func readReply(
        _ get: () throws -> (current: UInt16, max: UInt16)
    ) -> Result<BrightnessReading, BrightnessReadFailure> {
        do {
            let (current, maximum) = try get()
            guard let brightness = BrightnessReading(current: current, maximum: maximum) else {
                return .failure(.noReport)
            }
            return .success(brightness)
        } catch is DDCReplyError {
            return .failure(.noReport)
        } catch {
            return .failure(.noControl)
        }
    }

    public static func write(_ raw: UInt16, to display: DisplayInfo) throws {
        _ = try controller(for: display, writing: true).setVCP(code, value: raw)
    }

    private static func controller(for display: DisplayInfo, writing: Bool) throws -> DDCController {
        // Re-enumerate immediately before opening the transport. Unlike the menu provider, this needs no AppKit.
        let ids = try onlineDisplayIDs()
        let identity = EDIDIdentity(vendor: display.vendor, product: display.product, serial: display.serial)
        let location = DisplayLocation.forDisplay(display.id)
        guard !display.isBuiltin, ids.contains(display.id), CGDisplayIsBuiltin(display.id) == 0,
              identity == EDIDIdentity(displayID: display.id),
              display.location == location else {
            throw DDCServiceMatchError.noMatch(display.name)
        }

        let hasTwin = ids.contains { $0 != display.id && EDIDIdentity(displayID: $0) == identity }
        guard hasTwin == (display.hasDuplicateIdentity == true),
              location == nil || !ids.contains(where: {
                  $0 != display.id && DisplayLocation.forDisplay($0) == location
              }) else {
            throw DDCServiceMatchError.ambiguous(display.name)
        }
        return try DDCController(
            transport: IOAVServiceTransport.matching(display, requireLocation: writing && location != nil)
        )
    }
}
