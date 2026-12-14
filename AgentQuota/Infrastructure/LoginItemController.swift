import ServiceManagement

/// Thin seam over `SMAppService.mainApp` so status mapping and error propagation are unit-testable
/// without modifying the host's login items.
nonisolated protocol MainAppLoginService: Sendable {
    var status: SMAppService.Status { get }

    func register() throws
    func unregister() throws
    func openSystemSettingsLoginItems()
}

nonisolated private struct SystemMainAppLoginService: MainAppLoginService {
    var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    func register() throws {
        try SMAppService.mainApp.register()
    }

    func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// Manages launch-at-login registration directly through `SMAppService.mainApp`.
nonisolated struct LoginItemController: LoginItemControlling {
    private let service: any MainAppLoginService

    init(service: any MainAppLoginService = SystemMainAppLoginService()) {
        self.service = service
    }

    var status: LoginItemStatus {
        Self.mapStatus(service.status)
    }

    func register() throws {
        try service.register()
    }

    func unregister() throws {
        try service.unregister()
    }

    func openSystemSettings() {
        service.openSystemSettingsLoginItems()
    }

    static func mapStatus(_ status: SMAppService.Status) -> LoginItemStatus {
        switch status {
        case .enabled:
            .enabled
        case .notRegistered:
            .notRegistered
        case .requiresApproval:
            .requiresApproval
        case .notFound:
            .notFound
        @unknown default:
            .notFound
        }
    }
}
