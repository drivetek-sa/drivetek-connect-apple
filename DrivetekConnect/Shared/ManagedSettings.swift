import Combine
import Foundation
import os.log

/// Settings an organization's device management (MDM) sets for the app, so a managed device
/// signs in to the right server and organization without the user choosing them.
///
/// On iOS and iPadOS the MDM sends them as the app's managed configuration, which the system
/// keeps in the user defaults under `com.apple.configuration.managed`. On macOS the same
/// dictionary is read, and so are the keys a configuration profile's custom settings payload
/// forces in the app's own preference domain (`sa.drivetek.connect`); a forced key wins.
///
/// The names are the key set every Drivetek Connect app shares (the server repository's
/// directory and MDM design, section 5.2). This app reads these of them:
///
/// | Key | Type | Effect |
/// |---|---|---|
/// | `serverUrl` | string, `https://` | The server to sign in to. Sign-in skips the server choice. |
/// | `lockServer` | boolean, default true when `serverUrl` is set | No other server can be used to sign in. |
/// | `organizationId` | string | The organization selected after signing in. |
/// | `lockOrganization` | boolean, default false | Only `organizationId` is listed and used. |
/// | `loginHint` | string | Prefilled on the server's login page (for example the MDM's `$EMAIL`). |
/// | `alwaysOn` | boolean, default false | Connects automatically on every network; the user can't change it. |
/// | `autoUpdate` | `app` or `off`, default `app` | macOS: `off` turns off the app's own updates, so the MDM controls the version. Read at launch. |
/// | `allowSignOut` | boolean, default true | False hides Log Out and removing accounts. Drivetek's Apple apps only. |
/// | `enrollmentKey` | string | A client enrollment key: after signing in, the app enrolls this device in the organization with it (`AuthManager.enrollDeviceIfManaged`). |
///
/// The app reports how enrolling went back to the MDM as managed app feedback
/// (`com.apple.feedback.managed`, see `reportEnrollment`).
///
/// See "Managed devices (MDM)" in `DRIVETEK.md` for profile examples.
final class ManagedSettings: ObservableObject {
    static let shared = ManagedSettings()

    /// The managed configuration's keys.
    enum Key {
        static let serverUrl = "serverUrl"
        static let lockServer = "lockServer"
        static let organizationId = "organizationId"
        static let lockOrganization = "lockOrganization"
        static let loginHint = "loginHint"
        static let alwaysOn = "alwaysOn"
        static let autoUpdate = "autoUpdate"
        static let allowSignOut = "allowSignOut"
        static let enrollmentKey = "enrollmentKey"

        static let all = [
            serverUrl, lockServer, organizationId, lockOrganization, loginHint, alwaysOn,
            autoUpdate, allowSignOut, enrollmentKey,
        ]
    }

    /// Where the system keeps an app's managed configuration in its user defaults.
    static let managedConfigurationKey = "com.apple.configuration.managed"
    /// Where an app leaves feedback for its MDM to query.
    static let managedFeedbackKey = "com.apple.feedback.managed"

    struct Values: Equatable {
        var serverUrl: String?
        var lockServer: Bool?
        var organizationId: String?
        var lockOrganization = false
        var loginHint: String?
        var alwaysOn = false
        var autoUpdate: String?
        var allowSignOut = true
        var enrollmentKey: String?

        /// Whether the MDM set anything at all.
        var isEmpty: Bool { self == Values() }

        /// Reads the keys this app knows from a managed configuration dictionary. Values of the
        /// wrong type, and empty strings, count as not set. MDMs differ in how they send a
        /// boolean, so `true`, `1`, `"true"`, `"yes"` and `"1"` all mean true.
        init(_ dictionary: [String: Any] = [:]) {
            serverUrl = Self.string(dictionary[Key.serverUrl]).flatMap(Self.normalizedServerUrl)
            lockServer = Self.bool(dictionary[Key.lockServer])
            organizationId = Self.string(dictionary[Key.organizationId])
            lockOrganization = Self.bool(dictionary[Key.lockOrganization]) ?? false
            loginHint = Self.string(dictionary[Key.loginHint])
            alwaysOn = Self.bool(dictionary[Key.alwaysOn]) ?? false
            autoUpdate = Self.string(dictionary[Key.autoUpdate])?.lowercased()
            allowSignOut = Self.bool(dictionary[Key.allowSignOut]) ?? true
            enrollmentKey = Self.string(dictionary[Key.enrollmentKey])
        }

        private static func string(_ value: Any?) -> String? {
            guard let string = value as? String else { return nil }
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        private static func bool(_ value: Any?) -> Bool? {
            switch value {
            case let bool as Bool:
                return bool
            case let number as NSNumber:
                return number.boolValue
            case let string as String:
                switch string.trimmingCharacters(in: .whitespaces).lowercased() {
                case "true", "yes", "1": return true
                case "false", "no", "0": return false
                default: return nil
                }
            default:
                return nil
            }
        }

        /// The URL with `https://` when it has no scheme and without trailing slashes, the form
        /// accounts store; nil unless it's an `https` URL with a host. The key set requires
        /// `https`, so a plain `http://` server is ignored.
        static func normalizedServerUrl(_ url: String) -> String? {
            var normalized = url
            if !normalized.contains("://") {
                normalized = "https://" + normalized
            }
            normalized = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let components = URL(string: normalized),
                components.scheme?.lowercased() == "https",
                let host = components.host, !host.isEmpty
            else { return nil }
            return normalized
        }
    }

    @Published private(set) var values: Values

    /// The server the MDM set, offered first or, with `lockServer`, the only one.
    var serverUrl: String? { values.serverUrl }
    /// Whether sign-in may use only `serverUrl`: when the MDM set a server and didn't say
    /// otherwise.
    var lockServer: Bool { values.serverUrl != nil && (values.lockServer ?? true) }
    /// The only server sign-in may use, or nil when any is allowed.
    var lockedServerUrl: String? { lockServer ? values.serverUrl : nil }
    var organizationId: String? { values.organizationId }
    /// The only organization the app may use, or nil when any is allowed.
    var lockedOrganizationId: String? { values.lockOrganization ? values.organizationId : nil }
    var loginHint: String? { values.loginHint }
    var alwaysOn: Bool { values.alwaysOn }
    /// Whether the app updates itself (macOS: Sparkle), unless the MDM set `autoUpdate` to `off`.
    var allowsAppUpdates: Bool { values.autoUpdate != "off" }
    var allowSignOut: Bool { values.allowSignOut }
    /// The client enrollment key `<keyId>.<secret>`; a secret, never logged.
    var enrollmentKey: String? { values.enrollmentKey }

    /// The public part of `enrollmentKey`, before the first dot.
    var enrollmentKeyId: String? {
        guard let key = values.enrollmentKey, let dot = key.firstIndex(of: ".") else {
            return nil
        }
        return String(key[..<dot])
    }

    /// Leaves the enrollment's outcome for the MDM (managed app feedback): `enrolled`,
    /// `organizationId`, `approvalState` and `lastError`, with the time.
    func reportEnrollment(
        enrolled: Bool, organizationId: String, approvalState: String? = nil,
        error: String? = nil
    ) {
        var feedback: [String: Any] = [
            "enrolled": enrolled,
            "organizationId": organizationId,
            "reportedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        if let approvalState { feedback["approvalState"] = approvalState }
        if let error { feedback["lastError"] = error }
        defaults.set(feedback, forKey: Self.managedFeedbackKey)
    }

    private let defaults: UserDefaults
    private var observer: NSObjectProtocol?

    private let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect"
        return DrivetekConnectLog(subsystem: subsystem, category: "ManagedSettings")
    }()

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        values = Self.read(from: defaults)
        if !values.isEmpty {
            log(values)
        }
        // The system posts this when the MDM changes the configuration, among every other
        // change to the user defaults, so only a real change is published.
        // A singleton, so the observer is never removed.
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
            }
        }
    }

    func reload() {
        let newValues = Self.read(from: defaults)
        guard newValues != values else { return }
        log(newValues)
        values = newValues
    }

    private static func read(from defaults: UserDefaults) -> Values {
        var dictionary = defaults.dictionary(forKey: managedConfigurationKey) ?? [:]
        #if os(macOS)
            for key in Key.all where defaults.objectIsForced(forKey: key) {
                dictionary[key] = defaults.object(forKey: key)
            }
        #endif
        return Values(dictionary)
    }

    private func log(_ values: Values) {
        if values.isEmpty {
            os_log("No managed settings", log: logger, type: .info)
            return
        }
        os_log(
            "Managed settings: server=%{public}@ lockServer=%{public}d org=%{public}@ lockOrganization=%{public}d loginHint=%{public}@ alwaysOn=%{public}d autoUpdate=%{public}@ allowSignOut=%{public}d enrollmentKey=%{public}@",
            log: logger, type: .info,
            values.serverUrl ?? "-", values.serverUrl != nil && (values.lockServer ?? true) ? 1 : 0,
            values.organizationId ?? "-", values.lockOrganization ? 1 : 0,
            values.loginHint == nil ? "-" : "set", values.alwaysOn ? 1 : 0,
            values.autoUpdate ?? "-", values.allowSignOut ? 1 : 0,
            values.enrollmentKey == nil ? "-" : "set")
    }
}
