import Foundation
import Security
import os.log

#if os(macOS)
/// Moves what the Mac app saved under its earlier Pangolin names to the Drivetek Connect names,
/// so accounts, sessions and settings survive the rename:
///
/// - `~/Library/Application Support/Pangolin` becomes `.../DrivetekConnect`
///   (`AccountStoreLocation.directory`), with `pangolin.json` renamed `drivetek-connect.json`;
///   `accounts.json` and `cli.sock` keep their names, as the CLI's companion mode expects;
/// - Keychain items of the service `Pangolin: pangolin-macOS` move to `SecretManager.service`;
/// - the user defaults `net.pangolin.Pangolin.BlockPage.*` move to `sa.drivetek.connect.BlockPage.*`.
///
/// The log folders move when each process first writes its log (`LogFiles`), since the tunnel's
/// is root's. The bundle ID, App Group, Sparkle settings and the VPN configuration (found by the
/// tunnel's bundle ID, and already named "Drivetek Connect") never had the old name.
///
/// Each step reads the old name, writes the new one, then deletes the old one, and skips what is
/// already moved, so running it again does nothing. It runs once per launch, before anything
/// reads those files (`ConfigManager` and `AccountStoreLocation` start it), and logs what it
/// moves. The old names appear only here.
enum NameMigration {
    /// Evaluated once, on first use.
    static let ensured: Void = run()

    private static let legacyDirectoryName = "Pangolin"
    private static let legacyConfigFile = "pangolin.json"
    private static let legacyKeychainService = "Pangolin: pangolin-macOS"
    private static let legacyDefaultsPrefix = "net.pangolin.Pangolin.BlockPage."

    private static let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect"
        return DrivetekConnectLog(subsystem: subsystem, category: "NameMigration")
    }()

    private static func run() {
        moveApplicationSupport()
        moveKeychainItems()
        moveDefaults()
    }

    // MARK: - Application Support

    private static func moveApplicationSupport() {
        let fm = FileManager.default
        let directory = AccountStoreLocation.directoryURL
        let legacy = directory.deletingLastPathComponent()
            .appendingPathComponent(legacyDirectoryName, isDirectory: true)

        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue {
            if !fm.fileExists(atPath: directory.path) {
                do {
                    try fm.moveItem(at: legacy, to: directory)
                    os_log(
                        "Moved %{public}@ to %{public}@", log: logger, type: .info,
                        legacy.path, directory.path)
                } catch {
                    os_log(
                        "Failed to move %{public}@: %{public}@", log: logger, type: .error,
                        legacy.path, error.localizedDescription)
                }
            }
            // A folder left over from an interrupted move: bring over what isn't there yet.
            if fm.fileExists(atPath: legacy.path) {
                try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
                var complete = true
                for name in (try? fm.contentsOfDirectory(atPath: legacy.path)) ?? [] {
                    let source = legacy.appendingPathComponent(name)
                    let target = directory.appendingPathComponent(name)
                    if fm.fileExists(atPath: target.path) {
                        continue
                    }
                    do {
                        try fm.moveItem(at: source, to: target)
                        os_log(
                            "Moved %{public}@ to %{public}@", log: logger, type: .info,
                            source.path, target.path)
                    } catch {
                        complete = false
                        os_log(
                            "Failed to move %{public}@: %{public}@", log: logger, type: .error,
                            source.path, error.localizedDescription)
                    }
                }
                if complete {
                    try? fm.removeItem(at: legacy)
                }
            }
        }

        let legacyConfig = directory.appendingPathComponent(legacyConfigFile)
        let config = directory.appendingPathComponent(ConfigManager.configFileName)
        guard fm.fileExists(atPath: legacyConfig.path) else { return }
        do {
            if fm.fileExists(atPath: config.path) {
                // The new file is the one in use.
                try fm.removeItem(at: legacyConfig)
                os_log("Removed the superseded %{public}@", log: logger, type: .info, legacyConfig.path)
            } else {
                try fm.moveItem(at: legacyConfig, to: config)
                os_log(
                    "Renamed %{public}@ to %{public}@", log: logger, type: .info,
                    legacyConfigFile, ConfigManager.configFileName)
            }
        } catch {
            os_log(
                "Failed to rename %{public}@: %{public}@", log: logger, type: .error,
                legacyConfig.path, error.localizedDescription)
        }
    }

    // MARK: - Keychain

    /// The app's own Keychain items: session tokens and olm credentials, one item per key and
    /// user. Only this app reads them (the tunnel gets credentials in its configuration), and
    /// they carry no access group, so they keep their default access.
    private static func moveKeychainItems() {
        let list: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: legacyKeychainService,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(list as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]] else {
            if status != errSecItemNotFound {
                os_log(
                    "Failed to list the old Keychain items: %{public}d", log: logger, type: .error,
                    status)
            }
            return
        }

        var moved = 0
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String else { continue }
            let old: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: legacyKeychainService,
                kSecAttrAccount as String: account,
            ]
            var read = old
            read[kSecReturnData as String] = true
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            var data: AnyObject?
            let readStatus = SecItemCopyMatching(read as CFDictionary, &data)
            guard readStatus == errSecSuccess, let value = data as? Data else {
                os_log(
                    "Failed to read an old Keychain item: %{public}d", log: logger, type: .error,
                    readStatus)
                continue
            }
            let add: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: SecretManager.service,
                kSecAttrAccount as String: account,
                kSecValueData as String: value,
            ]
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            // A duplicate means the item was already saved under the new name; that copy wins.
            guard addStatus == errSecSuccess || addStatus == errSecDuplicateItem else {
                os_log(
                    "Failed to save a Keychain item under the new name: %{public}d", log: logger,
                    type: .error, addStatus)
                continue
            }
            SecItemDelete(old as CFDictionary)
            moved += 1
        }
        if moved > 0 {
            os_log(
                "Moved %{public}d Keychain items from %{public}@ to %{public}@", log: logger,
                type: .info, moved, legacyKeychainService, SecretManager.service)
        }
    }

    // MARK: - User defaults

    private static func moveDefaults() {
        let defaults = UserDefaults.standard
        let keys = [
            (legacyDefaultsPrefix + "userRemoved", BlockPageCA.removedKey),
            (legacyDefaultsPrefix + "declinedCAs", BlockPageTrustManager.declinedKey),
        ]
        for (old, new) in keys {
            guard let value = defaults.object(forKey: old) else { continue }
            if defaults.object(forKey: new) == nil {
                defaults.set(value, forKey: new)
            }
            defaults.removeObject(forKey: old)
            os_log("Moved the setting %{public}@ to %{public}@", log: logger, type: .info, old, new)
        }
    }
}
#endif
