import Foundation
import ServiceManagement
import Synchronization
import Testing

@testable import AgentQuota

private final class FakeMainAppLoginService: MainAppLoginService {
    private struct State {
        var status: SMAppService.Status
        var registerError: (any Error)?
        var unregisterError: (any Error)?
        var statusAfterRegister: SMAppService.Status?
        var statusAfterUnregister: SMAppService.Status?
        var registerCalls = 0
        var unregisterCalls = 0
        var openSettingsCalls = 0
    }

    private let state: Mutex<State>

    init(
        status: SMAppService.Status = .notRegistered,
        registerError: (any Error)? = nil,
        unregisterError: (any Error)? = nil,
        statusAfterRegister: SMAppService.Status? = .enabled,
        statusAfterUnregister: SMAppService.Status? = .notRegistered,
    ) {
        state = Mutex(
            State(
                status: status,
                registerError: registerError,
                unregisterError: unregisterError,
                statusAfterRegister: statusAfterRegister,
                statusAfterUnregister: statusAfterUnregister,
            )
        )
    }

    var status: SMAppService.Status {
        state.withLock { $0.status }
    }

    var registerCalls: Int {
        state.withLock { $0.registerCalls }
    }

    var unregisterCalls: Int {
        state.withLock { $0.unregisterCalls }
    }

    var openSettingsCalls: Int {
        state.withLock { $0.openSettingsCalls }
    }

    func setStatus(_ newStatus: SMAppService.Status) {
        state.withLock { $0.status = newStatus }
    }

    func register() throws {
        try state.withLock { state in
            state.registerCalls += 1
            if let error = state.registerError {
                throw error
            }
            if let next = state.statusAfterRegister {
                state.status = next
            }
        }
    }

    func unregister() throws {
        try state.withLock { state in
            state.unregisterCalls += 1
            if let error = state.unregisterError {
                throw error
            }
            if let next = state.statusAfterUnregister {
                state.status = next
            }
        }
    }

    func openSystemSettingsLoginItems() {
        state.withLock { $0.openSettingsCalls += 1 }
    }
}

private struct LoginServiceFailure: LocalizedError {
    let message: String

    var errorDescription: String? {
        message
    }
}

struct LoginItemControllerTests {
    @Test(arguments: [
        (SMAppService.Status.enabled, LoginItemStatus.enabled),
        (.notRegistered, .notRegistered),
        (.requiresApproval, .requiresApproval),
        (.notFound, .notFound),
    ])
    func mapsAllSMAppServiceStatuses(raw: SMAppService.Status, expected: LoginItemStatus) {
        let controller = LoginItemController(service: FakeMainAppLoginService(status: raw))

        #expect(controller.status == expected)
    }

    @Test func registersUnregistersAndOpensSystemSettings() throws {
        let service = FakeMainAppLoginService(status: .notRegistered)
        let controller = LoginItemController(service: service)

        #expect(controller.status == .notRegistered)

        try controller.register()
        #expect(service.registerCalls == 1)
        #expect(controller.status == .enabled)

        try controller.unregister()
        #expect(service.unregisterCalls == 1)
        #expect(controller.status == .notRegistered)

        controller.openSystemSettings()
        #expect(service.openSettingsCalls == 1)
    }

    @Test func reflectsRequiresApprovalAndExternalStatusChanges() throws {
        let service = FakeMainAppLoginService(
            status: .notRegistered,
            statusAfterRegister: .requiresApproval,
        )
        let controller = LoginItemController(service: service)

        try controller.register()
        #expect(controller.status == .requiresApproval)

        service.setStatus(.enabled)
        #expect(controller.status == .enabled)
    }

    @Test func propagatesRegisterAndUnregisterErrorsWithoutAlteringStatus() {
        let registerError = LoginServiceFailure(message: "Operation not permitted")
        let failingRegister = FakeMainAppLoginService(status: .notRegistered, registerError: registerError)
        let registerController = LoginItemController(service: failingRegister)

        #expect(throws: LoginServiceFailure.self) {
            try registerController.register()
        }
        #expect(registerController.status == .notRegistered)

        let unregisterError = LoginServiceFailure(message: "Could not unregister")
        let failingUnregister = FakeMainAppLoginService(status: .enabled, unregisterError: unregisterError)
        let unregisterController = LoginItemController(service: failingUnregister)

        #expect(throws: LoginServiceFailure.self) {
            try unregisterController.unregister()
        }
        #expect(unregisterController.status == .enabled)
    }
}
