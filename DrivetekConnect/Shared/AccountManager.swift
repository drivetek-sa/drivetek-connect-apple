import Combine
import Foundation
import SwiftUI
import os.log

class AccountManager: ObservableObject {
    @Published private(set) var store: AccountStore = .init()

    var activeAccount: Account? {
        if store.activeUserId.isEmpty {
            return nil
        }

        return store.accounts[store.activeUserId]
    }

    var accounts: [String: Account] {
        return store.accounts
    }

    var activeUserId: String {
        store.activeUserId
    }

    private let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect"
        return DrivetekConnectLog(subsystem: subsystem, category: "AccountManager")
    }()

    init() {
        load()
    }

    func load() {
        let url = AccountStoreLocation.url

        guard FileManager.default.fileExists(atPath: url.path) else {
            store = .init()
            return
        }

        do {
            let data = try Data(contentsOf: url)

            store = try JSONDecoder().decode(AccountStore.self, from: data)
        } catch {
            os_log(
                "Error loading account store: %{public}@", log: logger, type: .error,
                error.localizedDescription)
            store = .init()
        }
    }

    func save() -> Bool {
        let url = AccountStoreLocation.url

        do {
            let data = try JSONEncoder().encode(store)

            try data.write(to: url, options: [.atomic])

            return true
        } catch {
            os_log(
                "Error saving account store: %{public}@", log: logger, type: .error,
                error.localizedDescription)

            return false
        }
    }

    func addAccount(_ account: Account, makeActive: Bool = false) {
        var account = account
        // Re-login replaces the Account struct; keep any previously saved per-org settings.
        if let existing = store.accounts[account.userId],
            let settings = existing.orgSettings, !settings.isEmpty
        {
            account.orgSettings = settings
        }
        store.accounts[account.userId] = account

        if makeActive {
            store.activeUserId = account.userId
        }

        _ = save()
    }

    func setActiveUser(userId: String) {
        guard store.accounts[userId] != nil else {
            return
        }

        store.activeUserId = userId

        _ = save()
    }

    func setUserOrganization(userId: String, orgId: String) {
        if var account = store.accounts[userId] {
            account.orgId = orgId
            store.accounts[userId] = account
        }

        _ = save()
    }

    /// Settings for an org under the given account, or empty defaults if none are stored /
    /// the account is missing.
    func getOrgSettings(userId: String, orgId: String) -> Account.OrgSettings {
        store.accounts[userId]?.orgSettings?[orgId] ?? Account.OrgSettings()
    }

    /// Updates settings for an org under the given account. Empty settings remove that
    /// org's entry. Org IDs are only unique within the account, so the map lives on Account.
    func updateOrgSettings(
        userId: String, orgId: String, _ body: (inout Account.OrgSettings) -> Void
    ) {
        guard var account = store.accounts[userId] else { return }

        var settings = account.orgSettings ?? [:]
        var org = settings[orgId] ?? Account.OrgSettings()
        body(&org)
        if org.isEmpty {
            settings.removeValue(forKey: orgId)
        } else {
            settings[orgId] = org
        }
        account.orgSettings = settings.isEmpty ? nil : settings
        store.accounts[userId] = account
        _ = save()
    }

    func getServerSettings(userId: String, orgId: String) -> ClientSettings? {
        getOrgSettings(userId: userId, orgId: orgId).serverSettings
    }

    /// Keeps the settings a fetch answered for the org, and that one did.
    func setServerSettings(userId: String, orgId: String, settings: ClientSettings?) {
        updateOrgSettings(userId: userId, orgId: orgId) { orgSettings in
            orgSettings.serverSettings = settings
            orgSettings.serverSettingsFetched = true
        }
    }

    /// Whether the org locks its exit node as far as the kept settings say, nil when none
    /// were ever fetched for it.
    func knownExitNodeLock(userId: String, orgId: String) -> Bool? {
        let org = getOrgSettings(userId: userId, orgId: orgId)
        return ExitNodeLockCache.known(
            cached: org.serverSettings, fetched: org.serverSettingsFetched == true)
    }

    func getExitNode(userId: String, orgId: String) -> Int? {
        getOrgSettings(userId: userId, orgId: orgId).exitNodeResourceId
    }

    func setExitNode(userId: String, orgId: String, resourceId: Int?) {
        updateOrgSettings(userId: userId, orgId: orgId) { settings in
            settings.exitNodeResourceId = resourceId
        }
    }

    func updateAccountUserInfo(userId: String, username: String?, name: String?) {
        if var account = store.accounts[userId] {
            account.username = username
            account.name = name
            store.accounts[userId] = account
            _ = save()
        }
    }

    func activateAccount(userId: String) {
        guard store.accounts[userId] != nil else {
            os_log("Selected account %{public}@ oes not exist", log: logger, type: .error, userId)
            return
        }

        store.activeUserId = userId

        _ = save()
    }

    func removeAccount(userId: String) {
        store.accounts.removeValue(forKey: userId)

        if store.activeUserId == userId {
            store.activeUserId = ""
        }

        _ = save()
    }
}

enum AccountStoreLocation {
    /// The app's folder in Application Support. The CLI's companion mode finds the Mac app's
    /// accounts.json and cli.sock in it, so a new name changes there too.
    static let directoryName = "DrivetekConnect"

    /// `~/Library/Application Support/DrivetekConnect` (inside the container on iOS).
    static var directoryURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(directoryName, isDirectory: true)
    }

    /// The folder, created if missing, after moving the Mac app's earlier folder to it.
    static var directory: URL {
        #if os(macOS)
        _ = NameMigration.ensured
        #endif
        let dir = directoryURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var url: URL {
        directory.appendingPathComponent("accounts.json")
    }
}
