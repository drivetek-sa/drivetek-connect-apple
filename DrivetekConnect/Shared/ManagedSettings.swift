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
/// | Key | Type | Effect |
/// |---|---|---|
/// | `serverURL` | string | The only server the app signs in to. Sign-in skips the server choice. |
/// | `organizationID` | string | The only organization the app lists and connects to. |
/// | `username` | string | Prefilled on the server's login page (for example the MDM's `$EMAIL`). |
/// | `allowSignOut` | boolean, default true | False hides Log Out and removing accounts. |
/// | `alwaysOn` | boolean, default false | Connects automatically on every network; the user can't change it. |
/// | `allowUpdates` | boolean, default true | macOS: false turns off the app's own updates, so the MDM controls the version. Read at launch. |
///
/// See "Managed devices (MDM)" in `DRIVETEK.md` for profile examples.
final class ManagedSettings: ObservableObject {
    static let shared = ManagedSettings()

    /// The managed configuration's keys.
    enum Key {
        static let serverURL = "serverURL"
        static let organizationID = "organizationID"
        static let username = "username"
        static let allowSignOut = "allowSignOut"
        static let alwaysOn = "alwaysOn"
        static let allowUpdates = "allowUpdates"

        static let all = [serverURL, organizationID, username, allowSignOut, alwaysOn, allowUpdates]
    }

    /// Where the system keeps an app's managed configuration in its user defaults.
    static let managedConfigurationKey = "com.apple.configuration.managed"

    struct Values: Equatable {
        var serverURL: String?
        var organizationID: String?
        var username: String?
        var allowSignOut = true
        var alwaysOn = false
        var allowUpdates = true

        /// Whether the MDM set anything at all.
        var isEmpty: Bool { self == Values() }

        /// Reads the keys this app knows from a managed configuration dictionary. Values of the
        /// wrong type, and empty strings, count as not set. MDMs differ in how they send a
        /// boolean, so `true`, `1`, `"true"`, `"yes"` and `"1"` all mean true.
        init(_ dictionary: [String: Any] = [:]) {
            serverURL = Self.string(dictionary[Key.serverURL]).flatMap(Self.normalizedServerURL)
            organizationID = Self.string(dictionary[Key.organizationID])
            username = Self.string(dictionary[Key.username])
            allowSignOut = Self.bool(dictionary[Key.allowSignOut]) ?? true
            alwaysOn = Self.bool(dictionary[Key.alwaysOn]) ?? false
            allowUpdates = Self.bool(dictionary[Key.allowUpdates]) ?? true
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
        /// accounts store; nil unless it's an http(s) URL with a host.
        static func normalizedServerURL(_ url: String) -> String? {
            var normalized = url
            if !normalized.lowercased().hasPrefix("http://")
                && !normalized.lowercased().hasPrefix("https://")
            {
                normalized = "https://" + normalized
            }
            normalized = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let host = URL(string: normalized)?.host, !host.isEmpty else { return nil }
            return normalized
        }
    }

    @Published private(set) var values: Values

    var serverURL: String? { values.serverURL }
    var organizationID: String? { values.organizationID }
    var username: String? { values.username }
    var allowSignOut: Bool { values.allowSignOut }
    var alwaysOn: Bool { values.alwaysOn }
    var allowUpdates: Bool { values.allowUpdates }

    /// Whether `hostname` is the server the MDM set, or any server when it set none.
    func allowsServer(_ hostname: String) -> Bool {
        guard let serverURL else { return true }
        return Values.normalizedServerURL(hostname)?.lowercased() == serverURL.lowercased()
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
            "Managed settings: server=%{public}@ org=%{public}@ username=%{public}@ allowSignOut=%{public}d alwaysOn=%{public}d allowUpdates=%{public}d",
            log: logger, type: .info,
            values.serverURL ?? "-", values.organizationID ?? "-",
            values.username == nil ? "-" : "set",
            values.allowSignOut ? 1 : 0, values.alwaysOn ? 1 : 0, values.allowUpdates ? 1 : 0)
    }
}
