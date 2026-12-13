import AppIntents

enum DrivetekConnectIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notLoggedIn
    case noOrganizationSelected
    case appUnavailable
    case connectionFailed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notLoggedIn:
            return "Please open Drivetek Connect and log in first."
        case .noOrganizationSelected:
            return "Please open Drivetek Connect and select an organization first."
        case .appUnavailable:
            return "Drivetek Connect isn't ready yet. Please open the app and try again."
        case .connectionFailed(let message):
            return LocalizedStringResource(stringLiteral: message)
        }
    }
}
