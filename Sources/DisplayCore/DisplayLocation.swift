import CoreGraphics
import Darwin
import Foundation
import IOKit

@_weakLinked
@_silgen_name("CoreDisplay_DisplayCreateInfoDictionary")
private func CoreDisplay_DisplayCreateInfoDictionary(_ id: CGDirectDisplayID) -> Unmanaged<CFDictionary>?

enum DisplayLocation {
    private static let hasDisplayInfoSymbol: Bool = {
        guard let process = dlopen(nil, RTLD_LAZY) else { return false }
        defer { dlclose(process) }
        return dlsym(process, "CoreDisplay_DisplayCreateInfoDictionary") != nil
    }()

    static func forDisplay(_ id: CGDirectDisplayID) -> String? {
        guard hasDisplayInfoSymbol,
              let info = CoreDisplay_DisplayCreateInfoDictionary(id)?.takeRetainedValue() as? [String: Any],
              let path = info["IODisplayLocation"] as? String else { return nil }
        return controller(in: path)
    }

    static func forAVService(_ entry: io_service_t) -> String? {
        let location = IORegistryEntryCreateCFProperty(entry, "Location" as CFString, kCFAllocatorDefault, 0)
        guard location?.takeRetainedValue() as? String == "External" else { return nil }

        var path = [CChar](repeating: 0, count: MemoryLayout<io_string_t>.size)
        guard IORegistryEntryGetPath(entry, kIOServicePlane, &path) == KERN_SUCCESS,
              path.contains(0),
              let string = path.withUnsafeBufferPointer({ $0.baseAddress.flatMap(String.init(validatingCString:)) })
        else { return nil }
        return controller(in: string)
    }

    // A framebuffer hangs off an addressed display node. A proxy can have a
    // different canonical ancestry, but its EPIC endpoint names the same controller.
    static func controller(in path: String) -> String? {
        guard path.hasPrefix("IOService:/") else { return nil }
        let controllers = Set(path.split(separator: "/").compactMap { component -> String? in
            component.wholeMatch(of: /(disp(?:ext)?[0-9a-fA-F]+)(?:@[0-9a-fA-F]+|:dcpav-service-epic:[0-9]+)/)?
                .output.1.lowercased()
        })
        return controllers.count == 1 ? controllers.first : nil
    }
}
