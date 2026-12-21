@testable import AQPDisplayMenu
import Foundation
import ServiceManagement
import Testing

@MainActor
private final class FakeLoginItemService: LoginItemService {
    enum Failure: Error { case update }

    var status: SMAppService.Status = .notRegistered
    var statusAfterRegister: SMAppService.Status = .enabled
    var statusAfterFailedRegister: SMAppService.Status?
    var failUpdates = false
    var openedSettings = false
    var unregisterCalls = 0
    var unregisterError: (any Error)?

    func register() throws {
        if failUpdates {
            if let statusAfterFailedRegister { status = statusAfterFailedRegister }
            throw Failure.update
        }
        status = statusAfterRegister
    }

    func unregister() throws {
        unregisterCalls += 1
        if let unregisterError { throw unregisterError }
        if failUpdates { throw Failure.update }
        status = .notRegistered
    }

    func openLoginItemsSettings() {
        openedSettings = true
    }
}

@MainActor
private struct LaunchAgentFixture {
    static let label = "com.aqpintelligence.display.open-at-login"
    static let appPath = "/Applications/AQP Display.app"

    let main = FakeLoginItemService()
    let directory = (
        ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
    ).appendingPathComponent(UUID().uuidString)
    var agentsFolder: URL { directory.appendingPathComponent("LaunchAgents") }
    var agentURL: URL { agentsFolder.appendingPathComponent(Self.label + ".plist") }
    var agentExists: Bool { FileManager.default.fileExists(atPath: agentURL.path) }

    func makeModel(legacyStatus: SMAppService.Status = .notFound) -> MenuModel {
        let service = LaunchAgentLoginItemService(
            mainService: main, agentsFolder: agentsFolder, appPath: Self.appPath,
            legacyStatus: { url in
                #expect(url == agentURL)
                return legacyStatus
            }
        )
        return MenuModel(loginItemService: service)
    }

    func writeAgent(label: String = Self.label, appPath: String = Self.appPath) throws -> Data {
        try FileManager.default.createDirectory(at: agentsFolder, withIntermediateDirectories: true)
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-g", appPath],
            "RunAtLoad": true,
            "LimitLoadToSessionType": "Aqua",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL)
        return data
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
struct LoginItemTests {
    @Test func readsStatusAfterUpdatesAndExternalChanges() {
        let service = FakeLoginItemService()
        service.statusAfterRegister = .requiresApproval
        let model = MenuModel(loginItemService: service)
        #expect(model.showsOpenAtLogin)

        model.setOpenAtLogin(true)
        #expect(model.loginItemStatus == .requiresApproval)
        model.openLoginItemsSettings()
        #expect(service.openedSettings)

        service.status = .enabled
        model.refreshLoginItemStatus()
        #expect(model.loginItemStatus == .enabled)

        model.setOpenAtLogin(false)
        #expect(model.loginItemStatus == .notRegistered)
    }

    @Test func reportsUpdateFailuresAndClearsErrorAfterSuccess() {
        let service = FakeLoginItemService()
        let model = MenuModel(loginItemService: service)

        service.failUpdates = true
        model.setOpenAtLogin(true)
        #expect(model.loginItemError != nil)
        #expect(model.loginItemStatus == .notRegistered)

        service.failUpdates = false
        model.setOpenAtLogin(true)
        #expect(model.loginItemError == nil)
        #expect(model.loginItemStatus == .enabled)

        service.failUpdates = true
        model.setOpenAtLogin(false)
        #expect(model.loginItemError != nil)
        #expect(model.loginItemStatus == .enabled)
    }

    @Test func hidesToggleWithoutALoginItemService() {
        let model = MenuModel(loginItemService: nil)
        #expect(!model.showsOpenAtLogin)
    }

    @Test func mainRegistrationUsesNoAgentAndRemovesLeftovers() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        let model = fixture.makeModel()

        model.setOpenAtLogin(true)
        #expect(!fixture.agentExists)
        #expect(model.loginItemStatus == .enabled)
        #expect(model.loginItemError == nil)

        _ = try fixture.writeAgent()
        fixture.main.status = .notRegistered
        model.setOpenAtLogin(true)
        #expect(!fixture.agentExists)
        #expect(model.loginItemStatus == .enabled)
        #expect(model.loginItemError == nil)
    }

    @Test func mainRegistrationFailureWritesAgentAndEnablesToggle() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        fixture.main.failUpdates = true
        let model = fixture.makeModel()

        model.setOpenAtLogin(true)
        #expect(model.loginItemStatus == .enabled)
        #expect(model.loginItemError == nil)
        let data = try Data(contentsOf: fixture.agentURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        #expect(plist.count == 4)
        #expect(plist["Label"] as? String == LaunchAgentFixture.label)
        #expect(plist["ProgramArguments"] as? [String] == ["/usr/bin/open", "-g", LaunchAgentFixture.appPath])
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["LimitLoadToSessionType"] as? String == "Aqua")
    }

    @Test func mainApprovalRequiredAfterFailurePreventsFallback() {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        fixture.main.failUpdates = true
        fixture.main.statusAfterFailedRegister = .requiresApproval
        let model = fixture.makeModel()

        model.setOpenAtLogin(true)
        #expect(!fixture.agentExists)
        #expect(model.loginItemStatus == .requiresApproval)
        #expect(model.loginItemError != nil)
    }

    @Test func recognizesAndRemovesExistingAgentWithNoMainRegistration() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        _ = try fixture.writeAgent()
        fixture.main.failUpdates = true
        let model = fixture.makeModel()

        model.refreshLoginItemStatus()
        #expect(model.loginItemStatus == .enabled)
        model.setOpenAtLogin(false)
        #expect(!fixture.agentExists)
        #expect(fixture.main.unregisterCalls == 0)
        #expect(model.loginItemStatus == .notRegistered)
        #expect(model.loginItemError == nil)

        model.setOpenAtLogin(false)
        #expect(fixture.main.unregisterCalls == 1)
        #expect(model.loginItemError != nil)
    }

    @Test func turningOffRemovesBothTheMainRegistrationAndTheAgent() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        _ = try fixture.writeAgent()
        fixture.main.status = .enabled
        let model = fixture.makeModel()

        model.setOpenAtLogin(false)
        #expect(!fixture.agentExists)
        #expect(fixture.main.unregisterCalls == 1)
        #expect(model.loginItemStatus == .notRegistered)
        #expect(model.loginItemError == nil)
    }

    @Test func removesAgentAndHandlesAlreadyUnregisteredMainService() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        _ = try fixture.writeAgent()
        fixture.main.status = .requiresApproval
        fixture.main.unregisterError = NSError(domain: "SMAppServiceErrorDomain", code: kSMErrorJobNotFound)
        let model = fixture.makeModel()

        model.setOpenAtLogin(false)
        #expect(!fixture.agentExists)
        #expect(fixture.main.unregisterCalls == 1)
        #expect(model.loginItemError == nil)
    }

    @Test func rewritesAgentForAnotherAppPath() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        _ = try fixture.writeAgent(appPath: "/Previous/AQP Display.app")
        fixture.main.failUpdates = true
        let model = fixture.makeModel()

        model.refreshLoginItemStatus()
        #expect(model.loginItemStatus == .notRegistered)
        model.setOpenAtLogin(true)
        #expect(model.loginItemStatus == .enabled)
        #expect(model.loginItemError == nil)
    }

    @Test func preservesForeignFile() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        let original = try fixture.writeAgent(label: "example.foreign")
        fixture.main.failUpdates = true
        let model = fixture.makeModel()

        model.setOpenAtLogin(true)
        #expect(model.loginItemStatus == .notRegistered)
        #expect(model.loginItemError != nil)
        #expect(try Data(contentsOf: fixture.agentURL) == original)

        fixture.main.failUpdates = false
        model.setOpenAtLogin(true)
        #expect(try Data(contentsOf: fixture.agentURL) == original)
        model.setOpenAtLogin(false)
        #expect(try Data(contentsOf: fixture.agentURL) == original)
        #expect(model.loginItemStatus == .notRegistered)
    }

    @Test func reportsAgentWriteFailure() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        try Data().write(to: fixture.agentsFolder)
        fixture.main.failUpdates = true
        let model = fixture.makeModel()

        model.setOpenAtLogin(true)
        #expect(model.loginItemStatus == .notRegistered)
        #expect(model.loginItemError?.contains(fixture.agentURL.path) == true)
    }

    @Test func disabledAgentRequiresApproval() throws {
        let fixture = LaunchAgentFixture()
        defer { fixture.cleanUp() }
        _ = try fixture.writeAgent()
        let model = fixture.makeModel(legacyStatus: .requiresApproval)

        model.refreshLoginItemStatus()
        #expect(model.loginItemStatus == .requiresApproval)
    }
}
