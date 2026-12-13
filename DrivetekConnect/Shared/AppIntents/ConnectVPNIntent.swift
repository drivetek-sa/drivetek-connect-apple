import AppIntents

nonisolated struct ConnectVPNIntent: AppIntent {
    static var title: LocalizedStringResource = "Connect Drivetek"
    static var description = IntentDescription("Enables the Drivetek Connect VPN connection.")
    static var openAppWhenRun: Bool = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (tunnelManager, authManager, _) = try AppDependencies.shared.requireManagers()

        await AppDependencies.shared.ensureAuthLoaded()

        guard authManager.isAuthenticated else {
            throw DrivetekConnectIntentError.notLoggedIn
        }
        guard authManager.currentOrg != nil else {
            throw DrivetekConnectIntentError.noOrganizationSelected
        }

        await tunnelManager.connect()
        let finalStatus = await tunnelManager.waitUntilSettled()

        if let error = tunnelManager.lastConnectionError {
            throw DrivetekConnectIntentError.connectionFailed(error)
        }
        guard finalStatus == .connected else {
            throw DrivetekConnectIntentError.connectionFailed("Drivetek Connect didn't finish connecting.")
        }

        return .result(dialog: "Drivetek Connect: Connected.")
    }
}
