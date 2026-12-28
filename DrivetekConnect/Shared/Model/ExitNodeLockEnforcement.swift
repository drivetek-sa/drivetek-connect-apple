import Foundation

// The exit node lock's decisions that the app and the tunnel extension share. Pure: no I/O, so
// scripts/test-exit-node-lock.sh compiles and tests this file with Models.swift. The app's
// connect-time decisions (`ExitNodePlan`) are in Models.swift; the extension's own enforcement
// (`ExitNodeLockEnforcer`), which holds the lock when the app isn't running, is here and runs
// in PacketTunnel/Shared/ExitNodeLockGuard.swift.

// MARK: - Problems

/// Why the exit node an organization locks can't be used, or why the lock can't be checked.
/// The tunnel must not route without it: a lock fails closed.
nonisolated enum ExitNodeLockProblem: Equatable, Codable, Sendable {
    /// The server says so (`exitNodeLockUnavailable`). `reason` is its code: `notGateway`,
    /// `disabled`, `noSites`, `noAccess`, a code added later, or nil.
    case unavailable(reason: String?)
    /// The node isn't among the exit nodes the server lists for this device (enabled, with a
    /// site, and allowed): it changed after the settings were fetched, or a stock server that
    /// never sends `exitNodeLockUnavailable` locks a node this device can't use.
    case notListed
    /// The exit node list couldn't be fetched, and the last one fetched doesn't have the node.
    case lookupFailed
    /// Connected, but olm stopped routing through the node and it couldn't be selected again.
    case notInUse
    /// The org's client settings couldn't be fetched and none were known for it, so whether it
    /// locks its exit node is unknown (`ExitNodeLockRule`).
    case settingsUnknown

    /// Title of the alert or notification that shows `message` or `blockingMessage`.
    static let title = "Exit Node Unavailable"

    /// What the app tells the user when it refuses to connect. The app has no string catalog
    /// yet; this is its English text, as elsewhere.
    var message: String {
        switch self {
        case .unavailable(let reason):
            switch reason {
            case "notGateway":
                return "Your organization requires an exit node that is no longer set up as one, so Drivetek Connect won't connect. Ask your administrator."
            case "disabled":
                return "Your organization requires an exit node that is disabled, so Drivetek Connect won't connect. Ask your administrator."
            case "noSites":
                return "Your organization requires an exit node that has no site, so Drivetek Connect won't connect. Ask your administrator."
            case "noAccess":
                return "Your organization requires an exit node you don't have access to, so Drivetek Connect won't connect. Ask your administrator."
            default:
                return "Your organization requires an exit node that is unavailable, so Drivetek Connect won't connect. Ask your administrator."
            }
        case .notListed:
            return "Your organization requires an exit node this device can't use, so Drivetek Connect won't connect. Ask your administrator."
        case .lookupFailed:
            return "Couldn't look up the exit node your organization requires, so Drivetek Connect won't connect. Check your connection and try again."
        case .notInUse:
            return "Traffic stopped going through the exit node your organization requires. Connect again, or ask your administrator."
        case .settingsUnknown:
            return "Couldn't check whether your organization requires an exit node. Check your connection and try again."
        }
    }

    /// The cause alone, without what Drivetek Connect does about it.
    private var summary: String {
        switch self {
        case .unavailable(let reason):
            switch reason {
            case "notGateway":
                return "Your organization requires an exit node that is no longer set up as one."
            case "disabled":
                return "Your organization requires an exit node that is disabled."
            case "noSites":
                return "Your organization requires an exit node that has no site."
            case "noAccess":
                return "Your organization requires an exit node you don't have access to."
            default:
                return "Your organization requires an exit node that is unavailable."
            }
        case .notListed:
            return "Your organization requires an exit node this device can't use."
        case .lookupFailed:
            return "Couldn't look up the exit node your organization requires."
        case .notInUse:
            return "Traffic stopped going through the exit node your organization requires."
        case .settingsUnknown:
            return "Couldn't check whether your organization requires an exit node."
        }
    }

    /// What the tunnel extension's notification says when it stays up but blocks internet
    /// traffic (see `ExitNodeLockEnforcer`).
    var blockingMessage: String {
        summary
            + " Drivetek Connect blocks internet traffic until it can be used. Open the app to disconnect, or ask your administrator."
    }

    /// What the app shows while the tunnel extension blocks traffic for this reason, next to a
    /// Disconnect button.
    var blockingStatus: String {
        summary
            + " Drivetek Connect blocks internet traffic until it can be used. Disconnect to use the internet without the VPN, or ask your administrator."
    }

    /// Whether Connect refuses to start for it: the server says the node can't be used, so a
    /// tunnel could only block. A failed fetch or lookup starts the tunnel, whose extension
    /// blocks traffic until it can check.
    var refusesConnect: Bool {
        switch self {
        case .unavailable, .notListed: return true
        case .lookupFailed, .notInUse, .settingsUnknown: return false
        }
    }

    /// Whether the server's answer (its settings or exit node list) is the cause, rather than
    /// olm on this device or an unanswered fetch. Selecting the node again can't help then.
    var isServerReported: Bool {
        self != .notInUse && self != .settingsUnknown
    }
}

// MARK: - The lock rule

/// The one rule every Drivetek Connect app follows to learn an org's exit node lock from a
/// `GET /org/:orgId/my-client-settings` fetch:
///
/// - A lock known for the org is lifted only by a successful (2xx) answer that says it is
///   unlocked. Any error, timeout or 404 keeps it.
/// - With nothing known for the org, the server's own JSON "route not found" 404 means a server
///   without client settings, so unlocked; anything else leaves it unknown, which blocks
///   (fails closed) until a fetch answers.
nonisolated enum ExitNodeLockRule {
    /// How a settings fetch ended.
    enum Fetch: Equatable, Sendable {
        /// A 2xx answer; `locked` is whether it locks the exit node.
        case answered(locked: Bool)
        /// The server's own JSON "route not found" 404 (`ExitNodeLockAPI.isRouteNotFound`).
        case noSettingsRoute
        /// Anything else: a network error, a timeout, another status or body.
        case failed
    }

    /// Whether the org locks its exit node after `fetch`, from what was known before
    /// (`known`: nil when nothing was). nil: unknown, which blocks like a lock.
    static func state(after fetch: Fetch, known: Bool?) -> Bool? {
        switch fetch {
        case .answered(let locked):
            return locked
        case .noSettingsRoute:
            return known == true ? true : false
        case .failed:
            return known
        }
    }

    /// Whether traffic must be blocked outside the tunnel in `state`.
    static func blocks(_ state: Bool?) -> Bool {
        state != false
    }
}

// MARK: - Watching olm

/// Notices when olm, while connected, isn't routing through the locked exit node: the server
/// cleared the gateway (it pushes that when a node is disabled, loses its sites or access), or
/// olm couldn't establish it at connect. `gracePeriod` covers the moment between olm
/// registering and applying the gateway.
nonisolated struct LockedGatewayWatch {
    static let defaultGracePeriod: TimeInterval = 10

    var gracePeriod: TimeInterval
    private var missingSince: TimeInterval?

    /// Written out: before Swift 6.4 the memberwise initializer is private, because
    /// `missingSince` is.
    init(gracePeriod: TimeInterval = LockedGatewayWatch.defaultGracePeriod) {
        self.gracePeriod = gracePeriod
    }

    /// Records one status poll (`now` in seconds, e.g. `ProcessInfo.systemUptime`). Returns
    /// true, once, when `lockedId` has been locked and not in use for `gracePeriod`; it then
    /// starts over.
    mutating func observe(
        now: TimeInterval, live: Bool, lockedId: Int?, gatewayActive: Bool, gatewayId: Int?
    ) -> Bool {
        guard live, let lockedId, !(gatewayActive && gatewayId == lockedId) else {
            missingSince = nil
            return false
        }
        let since = missingSince ?? now
        missingSince = since
        guard now - since >= gracePeriod else { return false }
        missingSince = nil
        return true
    }

    mutating func reset() {
        missingSince = nil
    }
}

// MARK: - What the app hands the extension

/// Keys the app adds to the tunnel's start options (`startVPNTunnel` and the on-demand start
/// config in `providerConfiguration`) for the extension's enforcement.
nonisolated enum ExitNodeLockOptions {
    /// NSNumber (Bool): whether the org locks its exit node, as the app last learned it. When
    /// true, `gatewaySiteResourceId` and `gatewaySiteIds` name the node, or are absent while it
    /// can't be used (the extension then blocks and looks it up itself). Absent when the app
    /// has never learned it for the org (and in start configs saved by builds before this):
    /// unknown, which blocks until the extension's first fetch answers (`ExitNodeLockRule`).
    static let lockedKey = "exitNodeLocked"
    /// NSString: the session cookie's name, when the config overrides it.
    static let sessionCookieNameKey = "sessionCookieName"
    /// The API client's default session cookie name.
    static let defaultSessionCookieName = "p_session_token"
}

/// The locked exit node the extension routes through: the gateway site resource and its sites.
nonisolated struct ExitNodeLockTarget: Equatable, Sendable {
    let siteResourceId: Int
    let siteIds: [Int]
}

// MARK: - The server, as the extension reads it

/// What the extension needs from the server's API. The app's `APIClient` isn't in the
/// extension; these decode the same responses.
nonisolated enum ExitNodeLockAPI {
    /// The lock fields of `GET /org/:orgId/my-client-settings` (`ClientSettings` in the app).
    struct Settings: Decodable, Equatable, Sendable {
        var exitNodeLocked: Bool?
        var exitNodeSiteResourceId: Int?
        var exitNodeLockUnavailable: Bool?
        var exitNodeLockUnavailableReason: String?
    }

    /// One exit node in `GET /org/:orgId/site-resources?mode=gateway`.
    struct Gateway: Decodable, Equatable, Sendable {
        let siteResourceId: Int
        let mode: String
        let enabled: Bool
        let siteIds: [Int]
    }

    /// A settings fetch that the server answered as the lock rule reads it.
    enum SettingsAnswer: Equatable, Sendable {
        /// A 2xx answer: the org's settings, or nil when it manages none.
        case answered(Settings?)
        /// The server's own JSON "route not found" 404: a server without client settings.
        case noSettingsRoute
    }

    enum Failure: Error, Equatable {
        /// An HTTP status outside 2xx (other than the route-not-found 404 `decodeSettings`
        /// reports as `noSettingsRoute`).
        case http(Int)
        /// The server's envelope says the request failed.
        case rejected(String?)
        /// Not the JSON expected.
        case malformed
    }

    static let gatewayPageSize = 100

    private struct Envelope<T: Decodable>: Decodable {
        let data: T?
        let success: Bool?
        let error: Bool?
        let message: String?
    }

    /// The start of the message the server's `notFoundMiddleware` sends for an API path no
    /// route handles.
    static let routeNotFoundMessagePrefix = "The requests url is not found"

    private struct ErrorEnvelope: Decodable {
        let success: Bool?
        let error: Bool?
        let message: String?
    }

    private struct SettingsData: Decodable {
        let settings: Settings?
    }

    private struct GatewayPage: Decodable {
        let siteResources: [Gateway]
    }

    /// The server's base URL from the account's host name, as `APIClient` normalizes it.
    static func baseURL(_ endpoint: String) -> URL? {
        var normalized = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        if !normalized.hasPrefix("http://") && !normalized.hasPrefix("https://") {
            normalized = "https://" + normalized
        }
        normalized = normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: normalized)
    }

    static func settingsURL(base: URL, orgId: String) -> URL? {
        guard let org = orgId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(string: base.absoluteString + "/api/v1/org/\(org)/my-client-settings")
    }

    static func gatewaysURL(base: URL, orgId: String, page: Int) -> URL? {
        guard let org = orgId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(
            string: base.absoluteString
                + "/api/v1/org/\(org)/site-resources?mode=gateway&page=\(page)&pageSize=\(gatewayPageSize)"
        )
    }

    /// The settings fetch's answer: the settings the org manages for the user (nil when it
    /// manages none), or the server's own "route not found" 404 (a server that predates client
    /// settings). Any other status or body throws: what it means for the lock depends on what
    /// was known (`ExitNodeLockRule`). `APIClient.getMyClientSettings` reads it the same way.
    static func decodeSettings(statusCode: Int, data: Data) throws -> SettingsAnswer {
        if isRouteNotFound(statusCode: statusCode, data: data) { return .noSettingsRoute }
        let envelope: Envelope<SettingsData> = try decode(statusCode: statusCode, data: data)
        return .answered(envelope.data?.settings)
    }

    /// Whether this is the server's own JSON error for an API path no route handles (its
    /// `notFoundMiddleware`), rather than a 404 from a proxy, a missing org or anything else.
    static func isRouteNotFound(statusCode: Int, data: Data) -> Bool {
        guard statusCode == 404,
            let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data),
            envelope.error == true || envelope.success == false
        else { return false }
        return isRouteNotFoundMessage(envelope.message)
    }

    /// Whether `message` (an error envelope's) is the server's "route not found" message.
    static func isRouteNotFoundMessage(_ message: String?) -> Bool {
        message?.hasPrefix(routeNotFoundMessagePrefix) == true
    }

    /// Whether a request that carries the session cookie may follow a redirect from `original`
    /// to `target`: only to HTTPS on the same host and port (an upgrade from HTTP on the
    /// default ports counts). The cookie is set by hand, so URLSession would send it anywhere.
    static func allowsRedirect(from original: URL, to target: URL) -> Bool {
        guard target.scheme?.lowercased() == "https",
            let fromHost = original.host?.lowercased(), !fromHost.isEmpty,
            target.host?.lowercased() == fromHost
        else { return false }
        let targetPort = target.port ?? 443
        switch original.scheme?.lowercased() {
        case "https":
            return targetPort == (original.port ?? 443)
        case "http":
            return (original.port ?? 80) == 80 && targetPort == 443
        default:
            return false
        }
    }

    /// One page of the org's exit nodes, keeping only those that can carry traffic (gateway
    /// mode, enabled, with sites), as `APIClient.listGatewayResources` does. `isLast` is true
    /// when no further page needs fetching.
    static func decodeGatewayPage(statusCode: Int, data: Data) throws -> (
        gateways: [Gateway], isLast: Bool
    ) {
        let envelope: Envelope<GatewayPage> = try decode(statusCode: statusCode, data: data)
        guard let page = envelope.data else { throw Failure.malformed }
        let usable = page.siteResources.filter {
            $0.mode == "gateway" && $0.enabled && !$0.siteIds.isEmpty
        }
        return (usable, page.siteResources.count < gatewayPageSize)
    }

    private static func decode<T: Decodable>(statusCode: Int, data: Data) throws -> Envelope<T> {
        guard (200...299).contains(statusCode) else { throw Failure.http(statusCode) }
        guard let envelope = try? JSONDecoder().decode(Envelope<T>.self, from: data) else {
            throw Failure.malformed
        }
        if envelope.success == false || envelope.error == true {
            throw Failure.rejected(envelope.message)
        }
        return envelope
    }
}

/// Refuses, for requests that carry a `Cookie` header (the session token, set by hand), every
/// redirect `ExitNodeLockAPI.allowsRedirect` doesn't allow; the redirect response is then the
/// answer. The app's `APIClient` and the extension's settings fetches use it as their
/// URLSession's delegate. It uses the completion-handler form of the redirect callback: the
/// async form crashes the Swift 6.4 compiler while it emits the Objective-C thunk.
nonisolated final class SessionCookieRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.redirect(from: task.originalRequest, to: request))
    }

    /// What a redirect from `original` to `request` becomes: `request`, or nil to refuse it.
    static func redirect(from original: URLRequest?, to request: URLRequest) -> URLRequest? {
        guard let original, original.value(forHTTPHeaderField: "Cookie") != nil else {
            return request
        }
        guard let from = original.url, let to = request.url,
            ExitNodeLockAPI.allowsRedirect(from: from, to: to)
        else { return nil }
        return request
    }
}

// MARK: - olm, as the extension reads it

/// The parts of olm's status (its API's `/status`) the extension's enforcement needs.
nonisolated struct OlmLockStatus: Decodable, Equatable, Sendable {
    var connected = false
    var registered = false
    var gatewayActive = false
    var gatewaySiteResourceId: Int?
    var orgId: String?
    /// The sites olm has as peers. olm refuses to route through a site it has no peer for.
    var peerSiteIds: Set<Int> = []

    /// Registered and connected: the only state in which the gateway can be checked.
    var live: Bool { connected && registered }

    private enum CodingKeys: String, CodingKey {
        case connected, registered, gatewayActive, gatewaySiteResourceId, orgId, peers
    }

    /// Any JSON value, null included.
    private struct Ignored: Decodable {
        init(from decoder: Decoder) throws {}
    }

    init(
        connected: Bool = false, registered: Bool = false, gatewayActive: Bool = false,
        gatewaySiteResourceId: Int? = nil, orgId: String? = nil, peerSiteIds: Set<Int> = []
    ) {
        self.connected = connected
        self.registered = registered
        self.gatewayActive = gatewayActive
        self.gatewaySiteResourceId = gatewaySiteResourceId
        self.orgId = orgId
        self.peerSiteIds = peerSiteIds
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connected = try container.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        registered = try container.decodeIfPresent(Bool.self, forKey: .registered) ?? false
        gatewayActive = try container.decodeIfPresent(Bool.self, forKey: .gatewayActive) ?? false
        gatewaySiteResourceId = try container.decodeIfPresent(
            Int.self, forKey: .gatewaySiteResourceId)
        orgId = try container.decodeIfPresent(String.self, forKey: .orgId)
        // Go encodes the peer map's integer keys as strings.
        let peers = try container.decodeIfPresent([String: Ignored].self, forKey: .peers) ?? [:]
        peerSiteIds = Set(peers.keys.compactMap { Int($0) })
    }

    /// Decodes olm's status JSON; nil when it isn't status JSON.
    static func decode(_ json: String) -> OlmLockStatus? {
        try? JSONDecoder().decode(OlmLockStatus.self, from: Data(json.utf8))
    }
}

// MARK: - The extension's enforcement

/// What `ExitNodeLockEnforcer` asks the extension to do.
nonisolated enum ExitNodeLockAction: Equatable, Sendable {
    /// Whether traffic outside the tunnel is blocked changed: apply the network settings again.
    case applyRoutes
    /// Ask olm to route through this exit node, with these of its sites (those olm has peers
    /// for). Report the result with `selectFinished`.
    case select(siteResourceId: Int, siteIds: [Int])
    /// Fetch the client settings soon (`ExitNodeLockRefreshSpacing` may put it off): an
    /// administrator may have changed the lock. Report the result with `applySettings`,
    /// `applyNoSettingsRoute` or `settingsFetchFailed`.
    case refresh
    /// Fetch the client settings now, whenever the last fetch was: what was known no longer
    /// applies (olm switched orgs).
    case refreshNow
    /// Look up this exit node's sites in the org's exit node list. Report the result with
    /// `applyLookup`.
    case lookUp(siteResourceId: Int)
    /// Traffic is blocked for this reason; tell the user.
    case notify(ExitNodeLockProblem)
    /// The reason last notified no longer applies; withdraw it.
    case clearNotice
}

/// When the extension fetches the client settings for a `refresh` or `refreshNow`.
nonisolated struct ExitNodeLockRefreshSpacing {
    /// The least time between two fetches that a `refresh` asks for.
    static let minimum: TimeInterval = 30

    /// When the last fetch started (seconds of uptime), nil before the first.
    private(set) var lastFetch: TimeInterval?

    /// The delay before fetching for `action` at `now`, or nil to leave it to the fetch
    /// already scheduled. `refreshNow` always fetches at once.
    func delay(for action: ExitNodeLockAction, now: TimeInterval) -> TimeInterval? {
        switch action {
        case .refreshNow:
            return 0
        case .refresh:
            if let lastFetch, now - lastFetch < Self.minimum { return nil }
            return 0
        default:
            return nil
        }
    }

    mutating func fetchStarted(now: TimeInterval) {
        lastFetch = now
    }
}

/// What the extension reports to the app about the lock (provider message
/// `ExitNodeLockMessage.state`), so the app shows the extension's reason rather than guessing
/// from its own API calls, which may not get through while traffic is blocked.
nonisolated struct ExitNodeLockState: Codable, Equatable, Sendable {
    /// Every route goes into the tunnel: the org locks its exit node, or whether it does is
    /// unknown.
    var blocksOutsideTunnel: Bool
    /// Whether the org's lock is known (from the start options or a fetch).
    var lockKnown: Bool
    /// The node the extension routes through, nil while none is known to be usable.
    var siteResourceId: Int?
    /// Why traffic is blocked, when it is for a known reason.
    var problem: ExitNodeLockProblem?
}

/// The provider messages the app sends the extension about the lock (`handleAppMessage`).
nonisolated enum ExitNodeLockMessage {
    /// Answered with `ExitNodeLockState` as JSON.
    static let state = Data("drivetek.exitNodeLock.state".utf8)
    /// Check olm's org and fetch the client settings now (the app switched orgs or saw the
    /// settings change); answered like `state`.
    static let refresh = Data("drivetek.exitNodeLock.refresh".utf8)
}

/// The tunnel extension's own enforcement of an org's exit node lock, so it holds while the app
/// isn't running (on-demand and Always On starts, an administrator's change while the app is
/// closed).
///
/// While the org locks its exit node, or whether it does is unknown, the extension routes all
/// traffic into the tunnel (`blocksOutsideTunnel`, applied by `LockedTunnelRoutes`), whatever
/// olm's gateway state is: WireGuard drops whatever no site's AllowedIPs claim, so traffic is
/// blocked, not sent outside the tunnel, until olm routes through the locked node. On top of
/// that this:
///
/// - selects the locked node again when olm hasn't routed through it for the grace period
///   (`observe`, `selectFinished`), and calls traffic blocked (`notInUse`) after
///   `selectFailuresBeforeNotInUse` failed tries;
/// - follows the server's settings by `ExitNodeLockRule`: only a 2xx answer that says unlocked
///   lifts a known lock (`applySettings`); one that is added or moved to another node starts
///   the blocking and looks the node up (`applyLookup`); one the server reports unavailable
///   keeps blocking. Without a known lock, the server's "route not found" 404 means unlocked
///   (`applyNoSettingsRoute`) and a failed fetch blocks (`settingsFetchFailed`).
///
/// It never stops the tunnel. A system start (on-demand, Always On) that stopped itself would
/// be started again by the system at once, over and over, with traffic going out directly
/// between tries; staying up and blocking is the fail-closed state. The app shows the reason
/// (`state`) and offers Disconnect; it never disconnects for the lock by itself.
nonisolated struct ExitNodeLockEnforcer {
    /// Failed tries to select the locked node, one per grace period, before traffic counts as
    /// blocked (`notInUse`) and the user is told.
    static let selectFailuresBeforeNotInUse = 3
    /// How often to fetch the client settings while all is well, and while blocked, unknown or
    /// after a failed fetch.
    static let refreshInterval: TimeInterval = 300
    static let retryInterval: TimeInterval = 60

    /// Every route goes into the tunnel: the org locks its exit node, or (`lockKnown` false)
    /// whether it does is unknown.
    private(set) var locked: Bool
    /// Whether `locked` is known for the org, rather than assumed.
    private(set) var lockKnown: Bool
    /// The node to route through, nil while none is known to be usable.
    private(set) var target: ExitNodeLockTarget?
    /// Why traffic is blocked, when it is for a known reason.
    private(set) var problem: ExitNodeLockProblem?
    private var watch: LockedGatewayWatch
    private var failedSelects = 0
    /// Select as soon as olm is live, without waiting out the grace period: the node was just
    /// learned or became usable again.
    private var selectWhenLive = false
    private var pendingLookup: Int?

    /// From the start options: `locked` with the node they name; `locked` nil when the app
    /// didn't know (unknown, which blocks until a fetch answers). A lock without the node's
    /// sites starts without a target; the first fetch looks the node up.
    init(
        locked: Bool?, siteResourceId: Int?, siteIds: [Int],
        gracePeriod: TimeInterval = LockedGatewayWatch.defaultGracePeriod
    ) {
        self.locked = ExitNodeLockRule.blocks(locked)
        lockKnown = locked != nil
        watch = LockedGatewayWatch(gracePeriod: gracePeriod)
        if locked == true, let siteResourceId, siteResourceId > 0, !siteIds.isEmpty {
            target = ExitNodeLockTarget(siteResourceId: siteResourceId, siteIds: siteIds)
        }
    }

    /// Whether every route goes into the tunnel. True whenever the org locks its exit node,
    /// or whether it does is unknown, whether or not olm routes through it yet.
    var blocksOutsideTunnel: Bool { locked }

    /// What the extension reports to the app.
    var state: ExitNodeLockState {
        ExitNodeLockState(
            blocksOutsideTunnel: locked, lockKnown: lockKnown,
            siteResourceId: target?.siteResourceId, problem: problem)
    }

    /// How long until the next settings fetch.
    var nextRefreshInterval: TimeInterval {
        problem != nil || !lockKnown || (locked && target == nil)
            ? Self.retryInterval : Self.refreshInterval
    }

    /// Records one olm status poll (`now` in seconds of uptime).
    mutating func observe(now: TimeInterval, status: OlmLockStatus) -> [ExitNodeLockAction] {
        guard locked, let target else {
            watch.reset()
            return []
        }
        if status.live, status.gatewayActive,
            status.gatewaySiteResourceId == target.siteResourceId
        {
            watch.reset()
            failedSelects = 0
            selectWhenLive = false
            return problem == .notInUse ? clearProblem() : []
        }
        // The server says the node can't be used: selecting it can't help.
        if problem?.isServerReported == true {
            watch.reset()
            return []
        }

        let due: Bool
        if selectWhenLive && status.live {
            selectWhenLive = false
            watch.reset()
            due = true
        } else {
            due = watch.observe(
                now: now, live: status.live, lockedId: target.siteResourceId,
                gatewayActive: status.gatewayActive, gatewayId: status.gatewaySiteResourceId)
        }
        guard due else { return [] }

        // Not routing through the node: the server may have changed something, so ask it too.
        let siteIds = target.siteIds.filter { status.peerSiteIds.contains($0) }
        guard !siteIds.isEmpty else { return selectFailed() + [.refresh] }
        return [.select(siteResourceId: target.siteResourceId, siteIds: siteIds), .refresh]
    }

    /// Records the result of a `select`.
    mutating func selectFinished(succeeded: Bool) -> [ExitNodeLockAction] {
        // Success is confirmed by the next status poll showing the node in use.
        guard locked, !succeeded else { return [] }
        return selectFailed()
    }

    /// Records a 2xx settings answer: the org's settings, or nil when it manages none. The
    /// only answer that lifts a lock.
    mutating func applySettings(_ settings: ExitNodeLockAPI.Settings?) -> [ExitNodeLockAction] {
        lockKnown = true
        guard let settings, settings.exitNodeLocked == true else {
            guard locked else { return [] }
            // The lock was lifted (or there never was one): olm's own routes apply again.
            locked = false
            target = nil
            pendingLookup = nil
            failedSelects = 0
            selectWhenLive = false
            watch.reset()
            return [.applyRoutes] + clearProblem()
        }

        var actions: [ExitNodeLockAction] = []
        if !locked {
            locked = true
            actions.append(.applyRoutes)
        }
        if settings.exitNodeLockUnavailable == true {
            return actions + setProblem(.unavailable(reason: settings.exitNodeLockUnavailableReason))
        }
        guard let resourceId = settings.exitNodeSiteResourceId else {
            return actions + setProblem(.unavailable(reason: nil))
        }
        if let target, target.siteResourceId == resourceId {
            if let problem, problem.isServerReported {
                // Usable again.
                failedSelects = 0
                selectWhenLive = true
                return actions + clearProblem()
            }
            return actions
        }
        // Another node, or none known yet: its sites come from the org's exit node list. Until
        // then nothing is selected and traffic stays blocked.
        target = nil
        pendingLookup = resourceId
        return actions + [.lookUp(siteResourceId: resourceId)]
    }

    /// Records the server's own "route not found" 404 (a server without client settings):
    /// unlocked, unless a lock is known, which a 404 never lifts.
    mutating func applyNoSettingsRoute() -> [ExitNodeLockAction] {
        let after = ExitNodeLockRule.state(
            after: .noSettingsRoute, known: lockKnown ? locked : nil)
        guard after == false else { return settingsFetchFailed() }
        return applySettings(nil)
    }

    /// Records a settings fetch that failed (an error, a timeout, another status, the session
    /// refused). What was known stays; without it, traffic is blocked until a fetch answers.
    mutating func settingsFetchFailed() -> [ExitNodeLockAction] {
        guard !lockKnown else { return [] }
        var actions: [ExitNodeLockAction] = []
        if !locked {
            locked = true
            actions.append(.applyRoutes)
        }
        return actions + setProblem(.settingsUnknown)
    }

    /// Records a `lookUp`: the org's usable exit nodes, or nil when the list couldn't be
    /// fetched.
    mutating func applyLookup(siteResourceId: Int, gateways: [ExitNodeLockAPI.Gateway]?)
        -> [ExitNodeLockAction]
    {
        guard locked, pendingLookup == siteResourceId else { return [] }
        pendingLookup = nil
        guard let gateways else { return setProblem(.lookupFailed) }
        guard
            let gateway = gateways.first(where: {
                $0.siteResourceId == siteResourceId && $0.mode == "gateway" && $0.enabled
                    && !$0.siteIds.isEmpty
            })
        else { return setProblem(.notListed) }
        target = ExitNodeLockTarget(siteResourceId: gateway.siteResourceId, siteIds: gateway.siteIds)
        failedSelects = 0
        selectWhenLive = true
        watch.reset()
        return clearProblem()
    }

    /// olm moved to another org (an org switch in the app while connected). What the extension
    /// knew was the old org's: keep blocking if it did, forget its node, count the new org's
    /// lock as unknown, and fetch its settings at once (a failed fetch then blocks).
    mutating func orgChanged() -> [ExitNodeLockAction] {
        lockKnown = false
        target = nil
        pendingLookup = nil
        failedSelects = 0
        selectWhenLive = false
        watch.reset()
        return clearProblem() + [.refreshNow]
    }

    private mutating func selectFailed() -> [ExitNodeLockAction] {
        failedSelects += 1
        guard failedSelects >= Self.selectFailuresBeforeNotInUse else { return [] }
        return setProblem(.notInUse)
    }

    private mutating func setProblem(_ new: ExitNodeLockProblem) -> [ExitNodeLockAction] {
        guard problem != new else { return [] }
        problem = new
        return [.notify(new)]
    }

    private mutating func clearProblem() -> [ExitNodeLockAction] {
        guard problem != nil else { return [] }
        problem = nil
        return [.clearNotice]
    }
}
