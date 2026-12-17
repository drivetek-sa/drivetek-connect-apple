import Darwin
import DrivetekConnectGo
import Foundation
import os.log

#if os(iOS)
    import UserNotifications
#endif

/// Enforces the org's exit node lock from inside the tunnel extension, so it holds while the
/// app isn't running: on-demand and Always On starts, and an administrator's change while the
/// app is closed. The decisions are `ExitNodeLockEnforcer`'s; this feeds it olm's status and the
/// server's settings, and carries out what it asks:
///
/// - polls olm's status (`getOlmStatus`) and selects the locked node again (`selectGateway`)
///   when olm isn't routing through it;
/// - fetches the org's client settings at start, every 5 minutes (every minute while blocked,
///   unknown or after a failed fetch), when olm stops routing through the node, at once when
///   olm switches orgs, and when the app asks (`refreshNow`), with the session token the start
///   options already carry for olm (`userToken`);
/// - tells `TunnelAdapter` when blocking traffic outside the tunnel starts or stops
///   (`onBlockingChanged`), and the user why traffic is blocked (a notification on iOS; the
///   Mac's system extension runs as root, outside the user's session, so there it is logged),
///   and the app, which asks over provider messages (`state`).
///
/// Everything runs on `queue`, the queue `TunnelAdapter` polls olm's network settings on.
final class ExitNodeLockGuard {
    struct APIContext {
        let baseURL: URL
        let sessionToken: String
        let cookieName: String
    }

    /// Status poll interval while locked; while unlocked only every `unlockedPollEvery`-th poll
    /// runs, to notice an org switch.
    private static let statusPollInterval: TimeInterval = 2
    private static let unlockedPollEvery = 5
    /// The notification's identifier: one, so a newer reason replaces an older one.
    private static let noticeIdentifier = "exit-node-lock-blocked"

    private let queue: DispatchQueue
    private var enforcer: ExitNodeLockEnforcer
    private let api: APIContext?
    private var orgId: String
    private let session: URLSession
    private let userAgent: String
    private var statusTimer: DispatchSourceTimer?
    private var refreshTimer: DispatchSourceTimer?
    private var pollCount = 0
    private var spacing = ExitNodeLockRefreshSpacing()
    private var refreshInFlight = false
    /// The server refused the session token (expired or signed out): no more fetches.
    private var apiRefused = false
    private var stopped = false

    private let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect.PacketTunnel"
        return DrivetekConnectLog(subsystem: subsystem, category: "ExitNodeLock")
    }()

    /// Called on `queue` when `blocksOutsideTunnel` changes.
    var onBlockingChanged: (() -> Void)?

    /// Whether every route must go into the tunnel. Read on `queue` (or before `start`).
    var blocksOutsideTunnel: Bool { enforcer.blocksOutsideTunnel }

    init(queue: DispatchQueue, enforcer: ExitNodeLockEnforcer, orgId: String, api: APIContext?) {
        self.queue = queue
        self.enforcer = enforcer
        self.orgId = orgId
        self.api = api

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        // The session cookie is set by hand: refuse redirects that would carry it elsewhere.
        session = URLSession(
            configuration: configuration, delegate: SessionCookieRedirectGuard(),
            delegateQueue: nil)

        #if os(iOS)
            let platform = "ios"
        #else
            let platform = "macos"
        #endif
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        userAgent = "drivetek-connect-\(platform)-\(version)"

        if enforcer.blocksOutsideTunnel {
            os_log(
                "Exit node lock: %{public}@; traffic outside the tunnel is blocked", log: logger,
                type: .info,
                enforcer.lockKnown
                    ? "the org locks its exit node" : "whether the org locks its exit node is unknown")
        }
        if api == nil {
            os_log(
                "Exit node lock: no server address or session token; the lock can't be refreshed",
                log: logger, type: .error)
        }
    }

    func start() {
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(
                deadline: .now() + Self.statusPollInterval, repeating: Self.statusPollInterval)
            timer.setEventHandler { [weak self] in self?.pollStatus() }
            timer.resume()
            statusTimer = timer
            scheduleRefresh(after: 0)
        }
    }

    /// What the extension reports to the app, read on `queue`.
    func state(completion: @escaping (ExitNodeLockState) -> Void) {
        queue.async { [self] in completion(enforcer.state) }
    }

    /// The app switched orgs or saw the settings change: check olm's org and fetch the
    /// settings now, whenever the last fetch was.
    func refreshNow(completion: @escaping (ExitNodeLockState) -> Void) {
        queue.async { [self] in
            // Following olm to another org fetches by itself (orgChanged).
            let followed = !stopped && (Self.readOlmStatus().map(followOrg(of:)) ?? false)
            if !followed { perform([.refreshNow]) }
            completion(enforcer.state)
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            statusTimer?.cancel()
            refreshTimer?.cancel()
            statusTimer = nil
            refreshTimer = nil
            session.invalidateAndCancel()
        }
    }

    // MARK: - olm

    private func pollStatus() {
        guard !stopped else { return }
        pollCount += 1
        guard enforcer.locked || pollCount % Self.unlockedPollEvery == 0 else { return }
        guard let status = Self.readOlmStatus() else { return }
        if followOrg(of: status) { return }
        perform(enforcer.observe(now: ProcessInfo.processInfo.systemUptime, status: status))
    }

    /// Follows olm to the org it reports, when that is another one. Returns whether it was.
    private func followOrg(of status: OlmLockStatus) -> Bool {
        guard let statusOrg = status.orgId, !statusOrg.isEmpty, statusOrg != orgId else {
            return false
        }
        os_log(
            "Exit node lock: olm switched to org %{public}@; following its settings",
            log: logger, type: .info, statusOrg)
        orgId = statusOrg
        perform(enforcer.orgChanged())
        return true
    }

    private static func readOlmStatus() -> OlmLockStatus? {
        guard let result = DrivetekConnectGo.getOlmStatus() else { return nil }
        let json = String(cString: result)
        free(result)
        return OlmLockStatus.decode(json)
    }

    private func selectGateway(siteResourceId: Int, siteIds: [Int]) {
        guard let data = try? JSONSerialization.data(withJSONObject: siteIds),
            let json = String(data: data, encoding: .utf8),
            let jsonPtr = strdup(json)
        else {
            perform(enforcer.selectFinished(succeeded: false))
            return
        }
        defer { free(jsonPtr) }

        var message = "Failed to call Go selectGateway function (returned nil)"
        if let result = DrivetekConnectGo.selectGateway(Int32(siteResourceId), jsonPtr) {
            message = String(cString: result)
            free(result)
        }
        let succeeded = !message.hasPrefix("Error") && !message.hasPrefix("Failed")
        os_log(
            "Exit node lock: selecting the locked exit node %d again: %{public}@", log: logger,
            type: succeeded ? .info : .error, siteResourceId, message)
        perform(enforcer.selectFinished(succeeded: succeeded))
    }

    // MARK: - Acting on the enforcer's decisions

    private func perform(_ actions: [ExitNodeLockAction]) {
        for action in actions {
            switch action {
            case .applyRoutes:
                os_log(
                    "Exit node lock: %{public}@", log: logger, type: .info,
                    enforcer.blocksOutsideTunnel
                        ? "the org locks its exit node; blocking traffic outside the tunnel"
                        : "the org no longer locks its exit node; olm's routes apply")
                onBlockingChanged?()
            case .select(let siteResourceId, let siteIds):
                selectGateway(siteResourceId: siteResourceId, siteIds: siteIds)
            case .refresh, .refreshNow:
                let now = ProcessInfo.processInfo.systemUptime
                if let delay = spacing.delay(for: action, now: now) {
                    scheduleRefresh(after: delay)
                }
            case .lookUp(let siteResourceId):
                lookUp(siteResourceId: siteResourceId)
            case .notify(let problem):
                notify(problem)
            case .clearNotice:
                clearNotice()
            }
        }
    }

    private func notify(_ problem: ExitNodeLockProblem) {
        let message = problem.blockingMessage
        os_log("Exit node lock: %{public}@", log: logger, type: .error, message)
        #if os(iOS)
            let content = UNMutableNotificationContent()
            content.title = ExitNodeLockProblem.title
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: Self.noticeIdentifier, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request) { [logger] error in
                if let error {
                    os_log(
                        "Exit node lock: couldn't post the notification: %{public}@", log: logger,
                        type: .error, error.localizedDescription)
                }
            }
        #endif
    }

    private func clearNotice() {
        os_log("Exit node lock: the reason for blocking no longer applies", log: logger, type: .info)
        #if os(iOS)
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: [Self.noticeIdentifier])
            center.removePendingNotificationRequests(withIdentifiers: [Self.noticeIdentifier])
        #endif
    }

    // MARK: - The server

    private func scheduleRefresh(after delay: TimeInterval) {
        guard !stopped else { return }
        refreshTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + delay)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        refreshTimer = timer
    }

    private func refresh() {
        guard !stopped, !refreshInFlight else { return }
        guard !apiRefused, let api,
            let url = ExitNodeLockAPI.settingsURL(base: api.baseURL, orgId: orgId)
        else {
            // Nothing to fetch with: what was known stays, and without it traffic is blocked.
            perform(enforcer.settingsFetchFailed())
            return
        }
        refreshInFlight = true
        spacing.fetchStarted(now: ProcessInfo.processInfo.systemUptime)
        let requestedOrg = orgId

        get(url, api: api) { [weak self] statusCode, data, error in
            guard let self else { return }
            self.queue.async {
                self.refreshInFlight = false
                guard !self.stopped else { return }
                guard requestedOrg == self.orgId else {
                    // The org changed meanwhile; fetch the new one's.
                    self.scheduleRefresh(after: 0)
                    return
                }
                // By ExitNodeLockRule: only a 2xx answer lifts a known lock; without one known,
                // the server's "route not found" 404 means unlocked and anything else blocks.
                if let error {
                    os_log(
                        "Exit node lock: couldn't fetch the client settings: %{public}@",
                        log: self.logger, type: .error, error.localizedDescription)
                    self.perform(self.enforcer.settingsFetchFailed())
                } else {
                    do {
                        switch try ExitNodeLockAPI.decodeSettings(statusCode: statusCode, data: data) {
                        case .answered(let settings):
                            self.perform(self.enforcer.applySettings(settings))
                        case .noSettingsRoute:
                            os_log(
                                "Exit node lock: the server has no client settings route (HTTP 404)",
                                log: self.logger, type: .info)
                            self.perform(self.enforcer.applyNoSettingsRoute())
                        }
                    } catch ExitNodeLockAPI.Failure.http(let code) where code == 401 || code == 403 {
                        os_log(
                            "Exit node lock: the server refused the session token (HTTP %d); the lock is no longer refreshed",
                            log: self.logger, type: .error, code)
                        self.apiRefused = true
                        self.perform(self.enforcer.settingsFetchFailed())
                        return
                    } catch {
                        os_log(
                            "Exit node lock: couldn't read the client settings (HTTP %d): %{public}@",
                            log: self.logger, type: .error, statusCode, String(describing: error))
                        self.perform(self.enforcer.settingsFetchFailed())
                    }
                }
                self.scheduleRefresh(after: self.enforcer.nextRefreshInterval)
            }
        }
    }

    /// Fetches the org's exit node list, page by page, and hands it to the enforcer (nil when
    /// any page fails).
    private func lookUp(siteResourceId: Int) {
        guard !apiRefused, let api else {
            perform(enforcer.applyLookup(siteResourceId: siteResourceId, gateways: nil))
            return
        }
        fetchGateways(api: api, orgId: orgId, page: 1, collected: []) { [weak self] gateways in
            guard let self else { return }
            self.queue.async {
                guard !self.stopped else { return }
                self.perform(
                    self.enforcer.applyLookup(siteResourceId: siteResourceId, gateways: gateways))
            }
        }
    }

    private func fetchGateways(
        api: APIContext, orgId: String, page: Int, collected: [ExitNodeLockAPI.Gateway],
        completion: @escaping ([ExitNodeLockAPI.Gateway]?) -> Void
    ) {
        guard let url = ExitNodeLockAPI.gatewaysURL(base: api.baseURL, orgId: orgId, page: page)
        else {
            completion(nil)
            return
        }
        get(url, api: api) { [weak self] statusCode, data, error in
            guard let self, error == nil,
                let result = try? ExitNodeLockAPI.decodeGatewayPage(
                    statusCode: statusCode, data: data)
            else {
                completion(nil)
                return
            }
            let all = collected + result.gateways
            if result.isLast {
                completion(all)
            } else {
                self.fetchGateways(
                    api: api, orgId: orgId, page: page + 1, collected: all, completion: completion)
            }
        }
    }

    /// A GET to the server's API as the app's `APIClient` makes it.
    private func get(
        _ url: URL, api: APIContext, completion: @escaping (Int, Data, Error?) -> Void
    ) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("x-csrf-protection", forHTTPHeaderField: "X-CSRF-Token")
        request.setValue("\(api.cookieName)=\(api.sessionToken)", forHTTPHeaderField: "Cookie")
        session.dataTask(with: request) { data, response, error in
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            completion(statusCode, data ?? Data(), error)
        }.resume()
    }
}
