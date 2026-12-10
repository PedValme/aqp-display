import Foundation

public func selectDisplay(_ argument: String, from displays: [DisplayInfo]) throws -> DisplayInfo {
    let matches: [DisplayInfo]
    if argument.lowercased() == "main" {
        matches = displays.filter(\.isMain)
    } else if let id = UInt32(argument) {
        matches = displays.filter { $0.id == id }
    } else if argument.isEmpty || argument.utf8.allSatisfy({ (48...57).contains($0) }) {
        matches = []
    } else {
        matches = displays.filter { $0.name.range(of: argument, options: .caseInsensitive) != nil }
    }
    if let display = matches.first, matches.count == 1 { return display }

    let candidates = (matches.isEmpty ? displays : matches).map { "\($0.id) \($0.name)" }
    let reason = matches.isEmpty ? "No display matches" : "Multiple displays match"
    let names = candidates.isEmpty ? "none" : candidates.joined(separator: ", ")
    throw DisplaySelectionError(message: "\(reason) ‘\(argument)’. Candidates: \(names).")
}

public struct DisplaySelectionError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
}
