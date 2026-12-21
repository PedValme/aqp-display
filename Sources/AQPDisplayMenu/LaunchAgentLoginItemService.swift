import Foundation
import ServiceManagement

@MainActor
final class LaunchAgentLoginItemService: LoginItemService {
    private static let label = "com.aqpintelligence.display.open-at-login"

    private enum Agent {
        case missing
        case foreign
        case owned([String: Any])
    }

    private enum AgentError: LocalizedError {
        case occupied(URL)
        case update(URL, any Error)

        var errorDescription: String? {
            switch self {
            case .occupied(let url):
                "A different file already exists at \(url.path)."
            case .update(let url, let error):
                "Could not update the LaunchAgent at \(url.path): \(error.localizedDescription)"
            }
        }
    }

    private let mainService: any LoginItemService
    private let agentsFolder: URL
    private let agentURL: URL
    private let appPath: String
    private let legacyStatus: (URL) -> SMAppService.Status
    private let fileManager = FileManager.default

    init(
        mainService: any LoginItemService,
        agentsFolder: URL,
        appPath: String,
        legacyStatus: @escaping (URL) -> SMAppService.Status
    ) {
        self.mainService = mainService
        self.agentsFolder = agentsFolder
        self.agentURL = agentsFolder.appendingPathComponent(Self.label + ".plist")
        self.appPath = appPath
        self.legacyStatus = legacyStatus
    }

    var status: SMAppService.Status {
        let mainStatus = mainService.status
        guard mainStatus != .enabled, mainStatus != .requiresApproval,
              case .owned(let plist) = try? readAgent(),
              (plist["ProgramArguments"] as? [String]) == programArguments else {
            return mainStatus
        }
        return legacyStatus(agentURL) == .requiresApproval ? .requiresApproval : .enabled
    }

    func register() throws {
        do {
            try mainService.register()
        } catch {
            guard mainService.status != .requiresApproval else { throw error }
            try writeAgent()
            return
        }
        _ = try removeAgent()
    }

    func unregister() throws {
        let removedAgent = try removeAgent()
        let mainStatus = mainService.status
        guard !removedAgent || mainStatus == .enabled || mainStatus == .requiresApproval else { return }
        do {
            try mainService.unregister()
        } catch let error as NSError where removedAgent && error.code == kSMErrorJobNotFound &&
            error.domain == "SMAppServiceErrorDomain" {
            // The main service can disappear between the status check and unregistering it.
            // The SDK's error domain constant is only available on macOS 15 and later.
        }
    }

    func openLoginItemsSettings() {
        mainService.openLoginItemsSettings()
    }

    private var programArguments: [String] { ["/usr/bin/open", "-g", appPath] }

    private func readAgent() throws -> Agent {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try fileManager.attributesOfItem(atPath: agentURL.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { return .foreign }
        let data = try Data(contentsOf: agentURL)
        guard let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              plist["Label"] as? String == Self.label else { return .foreign }
        return .owned(plist)
    }

    private func writeAgent() throws {
        do {
            if case .foreign = try readAgent() { throw AgentError.occupied(agentURL) }
            let plist: [String: Any] = [
                "Label": Self.label,
                "ProgramArguments": programArguments,
                "RunAtLoad": true,
                "LimitLoadToSessionType": "Aqua",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try fileManager.createDirectory(at: agentsFolder, withIntermediateDirectories: true)
            try data.write(to: agentURL, options: .atomic)
        } catch let error as AgentError {
            throw error
        } catch {
            throw AgentError.update(agentURL, error)
        }
    }

    private func removeAgent() throws -> Bool {
        guard case .owned = try readAgent() else { return false }
        try fileManager.removeItem(at: agentURL)
        return true
    }
}
