import Combine
import Foundation
import UserNotifications
import os.log

#if os(iOS)
import UIKit
#else
import SystemConfiguration
#endif

/// A file this device received.
nonisolated struct DropArrival: Codable, Hashable, Identifiable, Sendable {
    let name: String
    let path: String
    /// Seconds since 1970.
    let time: Double

    var id: String { "\(time)|\(path)" }
    var url: URL { URL(fileURLWithPath: path) }
    var date: Date { Date(timeIntervalSince1970: time) }
}

/// A device's inbox on the server.
nonisolated struct DropInbox: Hashable, Identifiable, Sendable {
    let name: String
    /// Files waiting in it; nil when not counted.
    let waiting: Int?

    var id: String { name }
}

extension DropRules {
    /// The server's address from the org's private resource named `drop`, or nil.
    /// Mirrors the desktop app: a web link, else (older servers) an HTTP resource's domain.
    /// Here rather than in DropClient.swift, which the share extension compiles without the
    /// app's models.
    @MainActor
    static func base(from resource: LauncherResource) -> String? {
        guard resource.isPrivate, resource.enabled,
            resource.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(resourceName)
                == .orderedSame
        else { return nil }
        var raw = resource.accessUrl ?? ""
        if raw.isEmpty, resource.mode == "http" {
            let host = resource.accessCopyValue.trimmingCharacters(in: .whitespaces)
            if !host.isEmpty, !host.contains("/"), !host.contains(" ") { raw = "https://" + host }
        }
        guard let url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty
        else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        var path = url.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host)\(port)\(path)"
    }
}

enum DropPreferences {
    static let enabledKey = "dropEnabled"
    static let inboxKey = "dropInbox"
    static let historyKey = "dropReceived"
}

/// Drop for the current org: finds the org's `drop` resource, keeps this device's inbox
/// collected while connected, lists the other devices and sends files to them. One instance
/// lives for the whole app; it follows the account, org and tunnel by itself once started.
@MainActor
final class DropModel: ObservableObject {
    static let pollInterval: Duration = .seconds(3)
    /// How often the other inboxes are listed while nothing asks for them.
    static let inboxesInterval: TimeInterval = 60
    /// How long a found server is trusted before the org is asked again.
    static let rediscoverAfter: TimeInterval = 10 * 60
    /// How long to wait before asking again when the org has no `drop` resource.
    static let retryMissingAfter: TimeInterval = 2 * 60
    static let historyKeep = 20

    private static let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect"
        return DrivetekConnectLog(subsystem: subsystem, category: "Drop")
    }()

    /// The user's switch. On by default; Drop still needs the org's resource and a tunnel.
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: DropPreferences.enabledKey)
            publishShare()
            kick()
        }
    }
    /// This device's inbox name as typed; empty means the default.
    @Published var inboxSetting: String {
        didSet {
            guard inboxSetting != oldValue else { return }
            UserDefaults.standard.set(inboxSetting, forKey: DropPreferences.inboxKey)
            madeInbox = nil
            publishShare()
            kick()
        }
    }

    /// The org's Drop server, or nil when it has none (or nothing has looked yet).
    @Published private(set) var base: String?
    /// Every inbox on the server, this device's included.
    @Published private(set) var inboxes: [DropInbox] = []
    /// Newest first.
    @Published private(set) var received: [DropArrival] = []
    /// The inbox a send is going to, while one runs.
    @Published private(set) var sendingTo: String?
    /// 0…1 for the file being sent, nil when unknown.
    @Published private(set) var sendProgress: Double?
    /// The last failure, cleared by the next success.
    @Published private(set) var lastError: String?
    @Published private(set) var tunnelConnected = false
    /// The current org has been asked for its Drop server at least once.
    @Published private(set) var hasLookedUp = false

    private let apiClient: APIClient
    private let authManager: AuthManager
    private let accountManager: AccountManager
    private let tunnelManager: TunnelManager
    private var cancellables: Set<AnyCancellable> = []
    private var loop: Task<Void, Never>?
    private var sleeper: Task<Void, Never>?
    private var client: DropClient?
    /// The server, user and org `base` belongs to.
    private var scope: String?
    private var discoveredAt: Date = .distantPast
    private var inboxesAt: Date = .distantPast
    /// "base|inbox" once that inbox is known to exist.
    private var madeInbox: String?
    private var lastLoggedError: String?

    init(apiClient: APIClient, authManager: AuthManager, accountManager: AccountManager, tunnelManager: TunnelManager) {
        self.apiClient = apiClient
        self.authManager = authManager
        self.accountManager = accountManager
        self.tunnelManager = tunnelManager
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: DropPreferences.enabledKey) as? Bool ?? true
        inboxSetting = defaults.string(forKey: DropPreferences.inboxKey) ?? ""
        if let data = defaults.data(forKey: DropPreferences.historyKey),
            let saved = try? JSONDecoder().decode([DropArrival].self, from: data)
        {
            received = saved
        }
    }

    // MARK: State for the UI

    /// This device's inbox: the setting, else a name from the device.
    var myInbox: String {
        let typed = DropRules.inboxName(inboxSetting)
        return typed.isEmpty ? Self.defaultInbox : typed
    }

    /// Drop can be used now: switched on, connected, and the org has a server.
    var isAvailable: Bool { isEnabled && tunnelConnected && base != nil }

    /// The inboxes files can be sent to: every device but this one.
    var targets: [DropInbox] { inboxes.filter { $0.name != myInbox } }

    /// Files waiting for this device, when counted.
    var waitingHere: Int? { inboxes.first(where: { $0.name == myInbox })?.waiting }

    /// Why Drop can't be used now, for the UI; nil when it can.
    var unavailableReason: String? {
        if !isEnabled { return "Drop is turned off." }
        if authManager.currentOrg == nil { return "Choose an organization to use Drop." }
        if !tunnelConnected { return "Connect to send and receive files." }
        if base == nil {
            if !hasLookedUp { return "Looking for this organization's Drop server…" }
            return "This organization has no Drop server: a private resource named “drop”."
        }
        return nil
    }

    /// Received files that are still where they were saved.
    var receivedPresent: [DropArrival] {
        received.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Where received files go.
    static var saveFolder: URL {
        #if os(iOS)
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #else
        let fm = FileManager.default
        if let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first,
            fm.isWritableFile(atPath: downloads.path)
        {
            return downloads
        }
        return fm.homeDirectoryForCurrentUser.appendingPathComponent("Drop", isDirectory: true)
        #endif
    }

    static var defaultInbox: String {
        #if os(iOS)
        // Without a special entitlement this is the model ("iPhone"), which suits a phone.
        return DropRules.defaultInbox(hostname: UIDevice.current.name)
        #else
        let local = SCDynamicStoreCopyLocalHostName(nil) as String?
        return DropRules.defaultInbox(hostname: local ?? ProcessInfo.processInfo.hostName)
        #endif
    }

    // MARK: Running

    /// Starts following the account, org and tunnel. Safe to call more than once.
    func start() {
        guard loop == nil else { return }
        tunnelConnected = tunnelManager.status == .connected
        tunnelManager.$status
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self else { return }
                self.tunnelConnected = status == .connected
                self.kick()
            }
            .store(in: &cancellables)
        authManager.$currentOrg
            .map { $0?.orgId }
            .removeDuplicates()
            .sink { [weak self] _ in self?.kick() }
            .store(in: &cancellables)
        // The macOS Settings window writes the preferences directly.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reloadPreferences() }
            .store(in: &cancellables)
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.round()
                let sleeper = Task { _ = try? await Task.sleep(for: Self.pollInterval) }
                self.sleeper = sleeper
                await sleeper.value
            }
        }
    }

    private func reloadPreferences() {
        let defaults = UserDefaults.standard
        let enabled = defaults.object(forKey: DropPreferences.enabledKey) as? Bool ?? true
        let inbox = defaults.string(forKey: DropPreferences.inboxKey) ?? ""
        if enabled != isEnabled { isEnabled = enabled }
        if inbox != inboxSetting { inboxSetting = inbox }
    }

    /// Runs the next round now instead of after the poll interval.
    func kick() {
        sleeper?.cancel()
    }

    /// Collects and lists the inboxes now, e.g. for pull to refresh or opening the menu.
    func refreshNow() async {
        inboxesAt = .distantPast
        if base == nil { discoveredAt = .distantPast }
        await round()
    }

    private var currentScope: String? {
        guard authManager.isAuthenticated, !authManager.sessionExpired,
            let orgId = authManager.currentOrg?.orgId
        else { return nil }
        return [apiClient.currentBaseURL, accountManager.activeAccount?.userId ?? "", orgId]
            .joined(separator: "|")
    }

    private var isRunningRound = false

    /// One pass: find the server for the current org when needed, make sure this device's
    /// inbox exists, now and then list the other inboxes, and collect this device's files.
    private func round() async {
        guard !isRunningRound else { return }
        isRunningRound = true
        defer { isRunningRound = false }

        let scope = currentScope
        if scope != self.scope {
            self.scope = scope
            base = nil
            client = nil
            inboxes = []
            madeInbox = nil
            lastError = nil
            hasLookedUp = false
            discoveredAt = .distantPast
            publishShare()
        }
        guard isEnabled, let scope, tunnelConnected else { return }

        let age = Date().timeIntervalSince(discoveredAt)
        if age > (base == nil ? Self.retryMissingAfter : Self.rediscoverAfter) {
            await discover(scope)
        }
        guard let client, self.scope == scope else { return }

        let inbox = myInbox
        do {
            if madeInbox != "\(client.base)|\(inbox)" {
                try await client.makeInbox(inbox)
                madeInbox = "\(client.base)|\(inbox)"
                inboxesAt = .distantPast
            }
            if Date().timeIntervalSince(inboxesAt) > Self.inboxesInterval {
                try await listInboxes(client)
            }
            try await collect(client, inbox: inbox)
            note(nil)
        } catch {
            note(error)
        }
    }

    private func discover(_ scope: String) async {
        guard let orgId = authManager.currentOrg?.orgId else { return }
        discoveredAt = Date()
        do {
            let page = try await apiClient.listLauncherPrivateResources(
                orgId: orgId, query: DropRules.resourceName, page: 1, pageSize: 25)
            guard self.scope == scope else { return }
            hasLookedUp = true
            let found = page.resources.compactMap { DropRules.base(from: $0) }.first
            if found != base {
                os_log("Drop server: %{public}@", log: Self.logger, type: .info, found ?? "none")
                base = found
                client = found.map { DropClient(base: $0) }
                inboxes = []
                madeInbox = nil
                inboxesAt = .distantPast
            }
            publishShare()
        } catch {
            // Try again soon rather than after the usual wait.
            discoveredAt = Date().addingTimeInterval(-Self.retryMissingAfter + 30)
            note(error)
        }
    }

    private func listInboxes(_ client: DropClient) async throws {
        let names = try await client.inboxes()
        var list: [DropInbox] = []
        for name in names {
            let waiting = try? await client.files(name).count
            list.append(DropInbox(name: name, waiting: waiting))
        }
        inboxesAt = Date()
        if client === self.client {
            inboxes = list
            publishShare()
        }
    }

    /// Leaves what the share extension needs in the App Group (DropShareStore).
    private func publishShare() {
        var snapshot = DropShareSnapshot(
            scope: scope, base: base, inbox: myInbox, inboxes: inboxes.map(\.name), enabled: isEnabled)
        // Not looked up yet in this run (not connected since launch, say): keep what an
        // earlier run found for the same account and org.
        if !hasLookedUp, let stored = DropShareStore.load(), stored.scope == scope {
            snapshot.base = stored.base
            if snapshot.inboxes.isEmpty { snapshot.inboxes = stored.inboxes }
        }
        DropShareStore.save(snapshot)
    }

    private func collect(_ client: DropClient, inbox: String) async throws {
        let files = try await client.files(inbox)
        updateWaiting(inbox, files.count)
        guard !files.isEmpty else { return }
        let busy = await client.busy()
        var got: [DropArrival] = []
        var failure: Error?
        for entry in files where DropRules.isReady(entry, inbox: inbox, busy: busy, now: Date()) {
            guard DropRules.isUsableFileName(entry.name) else { continue }
            do {
                let temp = try await client.fetch(inbox, entry.name)
                defer { try? FileManager.default.removeItem(at: temp.deletingLastPathComponent()) }
                let saved = try Self.save(temp, as: entry.name)
                try await client.delete(inbox, entry.name)
                got.append(DropArrival(name: saved.lastPathComponent, path: saved.path, time: Date().timeIntervalSince1970))
            } catch let error as DropError where error.isNotFound {
                // Another receiver on this inbox took it first.
                continue
            } catch {
                failure = error
            }
        }
        if !got.isEmpty {
            remember(got)
            updateWaiting(inbox, max(0, files.count - got.count))
            os_log("Received %{public}d file(s)", log: Self.logger, type: .info, got.count)
            await Self.announce(got)
        }
        if let failure { throw failure }
    }

    private func updateWaiting(_ inbox: String, _ count: Int) {
        guard let i = inboxes.firstIndex(where: { $0.name == inbox }), inboxes[i].waiting != count else { return }
        inboxes[i] = DropInbox(name: inbox, waiting: count)
    }

    /// Moves a downloaded file into the save folder under a free name.
    private static func save(_ file: URL, as name: String) throws -> URL {
        let fm = FileManager.default
        let folder = saveFolder
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let free = DropRules.freeName(name) { fm.fileExists(atPath: folder.appendingPathComponent($0).path) }
        let target = folder.appendingPathComponent(free)
        try fm.moveItem(at: file, to: target)
        return target
    }

    private func remember(_ items: [DropArrival]) {
        received = Array((items.reversed() + received).prefix(Self.historyKeep))
        if let data = try? JSONEncoder().encode(received) {
            UserDefaults.standard.set(data, forKey: DropPreferences.historyKey)
        }
    }

    func clearHistory() {
        received = []
        UserDefaults.standard.removeObject(forKey: DropPreferences.historyKey)
    }

    private func note(_ error: Error?) {
        guard let error else {
            lastError = nil
            lastLoggedError = nil
            return
        }
        let text = error.localizedDescription
        lastError = text
        // Polling repeats a failure every few seconds; log each distinct one once.
        if text != lastLoggedError {
            lastLoggedError = text
            os_log("Drop: %{public}@", log: Self.logger, type: .error, text)
        }
    }

    // MARK: Sending

    /// Sends `files` to `inbox` one after another. Returns how many arrived; a failure stops
    /// the rest and is in `lastError`.
    @discardableResult
    func send(_ files: [URL], to inbox: String) async -> Int {
        guard let client, sendingTo == nil, !files.isEmpty else { return 0 }
        sendingTo = inbox
        sendProgress = nil
        defer {
            sendingTo = nil
            sendProgress = nil
        }
        var sent = 0
        for file in files {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            do {
                sendProgress = 0
                try await client.send(file, to: inbox) { [weak self] done, total in
                    guard total > 0, let model = self else { return }
                    let fraction = Double(done) / Double(total)
                    Task { @MainActor in model.sendProgress = fraction }
                }
                sent += 1
            } catch {
                note(error)
                break
            }
        }
        if sent > 0 {
            if sent == files.count { lastError = nil }
            inboxesAt = .distantPast
            kick()
        }
        return sent
    }

    // MARK: Notifications

    private static func announce(_ items: [DropArrival]) async {
        var lines = items.prefix(3).map(\.name)
        if items.count > 3 { lines.append("and \(items.count - 3) more") }
        #if os(iOS)
        lines.append("In Files › On My iPhone › Drivetek Connect")
        #else
        lines.append("In \(saveFolder.lastPathComponent)")
        #endif
        await post(
            title: items.count == 1 ? "File received" : "\(items.count) files received",
            body: lines.joined(separator: "\n"))
    }

    /// Posts a notification, asking for permission the first time.
    static func post(title: String, body: String) async {
        let center = UNUserNotificationCenter.current()
        var status = await center.notificationSettings().authorizationStatus
        if status == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            status = await center.notificationSettings().authorizationStatus
        }
        #if os(iOS)
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        #else
        guard status == .authorized || status == .provisional else { return }
        #endif
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "drop-\(UUID().uuidString)", content: content, trigger: nil)
        try? await center.add(request)
    }
}
