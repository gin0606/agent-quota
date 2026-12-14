/// Registration state of launching the app at login, mirroring `SMAppService.Status`.
nonisolated enum LoginItemStatus: Hashable, Sendable {
    case enabled
    case notRegistered
    case requiresApproval
    case notFound
}

/// Controls login item registration using OS state as the single source of truth.
nonisolated protocol LoginItemControlling: Sendable {
    var status: LoginItemStatus { get }

    func register() throws
    func unregister() throws
    func openSystemSettings()
}
