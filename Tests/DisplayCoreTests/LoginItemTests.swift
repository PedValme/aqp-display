@testable import AQPDisplayMenu
import ServiceManagement
import Testing

@MainActor
private final class FakeLoginItemService: LoginItemService {
    enum Failure: Error { case update }

    var status: SMAppService.Status = .notRegistered
    var statusAfterRegister: SMAppService.Status = .enabled
    var failUpdates = false
    var openedSettings = false

    func register() throws {
        if failUpdates { throw Failure.update }
        status = statusAfterRegister
    }

    func unregister() throws {
        if failUpdates { throw Failure.update }
        status = .notRegistered
    }

    func openLoginItemsSettings() {
        openedSettings = true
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
}
