import Foundation

// The exit node lock's decisions that the app and the tunnel extension share. Pure: no I/O, so
// scripts/test-exit-node-lock.sh compiles and tests this file with Models.swift. The app's
// connect-time decisions (`ExitNodePlan`) are in Models.swift; the extension's own enforcement
// (`ExitNodeLockEnforcer`), which holds the lock when the app isn't running, is here and runs
// in PacketTunnel/Shared/ExitNodeLockGuard.swift.

// MARK: - Problems

/// Why the exit node an organization locks can't be used. The tunnel must not route without
/// it: a lock fails closed.
nonisolated enum ExitNodeLockProblem: Equatable, Sendable {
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

    /// Title of the alert or notification that shows `message` or `blockingMessage`.
    static let title = "Exit Node Unavailable"

    /// What the app tells the user when it refuses to connect or disconnects. The app has no
    /// string catalog yet; this is its English text, as elsewhere.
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
            return "Traffic stopped going through the exit node your organization requires, so Drivetek Connect disconnected. Connect again, or ask your administrator."
        }
    }

    /// What the tunnel extension tells the user when it stays up but blocks internet traffic
    /// (see `ExitNodeLockEnforcer`).
    var blockingMessage: String {
        let summary: String
        switch self {
        case .unavailable(let reason):
            switch reason {
            case "notGateway":
                summary = "Your organization requires an exit node that is no longer set up as one."
            case "disabled":
                summary = "Your organization requires an exit node that is disabled."
            case "noSites":
                summary = "Your organization requires an exit node that has no site."
            case "noAccess":
                summary = "Your organization requires an exit node you don't have access to."
            default:
                summary = "Your organization requires an exit node that is unavailable."
            }
        case .notListed:
            summary = "Your organization requires an exit node this device can't use."
        case .lookupFailed:
            summary = "Couldn't look up the exit node your organization requires."
        case .notInUse:
            summary = "Traffic stopped going through the exit node your organization requires."
        }
        return summary
            + " Drivetek Connect blocks internet traffic until it can be used. Open the app to disconnect, or ask your administrator."
    }

    /// Whether the server's answer (its settings or exit node list) is the cause, rather than
    /// olm on this device. Selecting the node again can't help then.
    var isServerReported: Bool {
        self != .notInUse
    }
}

// MARK: - Watching olm

/// Notices when olm, while connected, isn't routing through the locked exit node: the server
/// cleared the gateway (it pushes that when a node is disabled, loses its sites or access), or
/// olm couldn't establish it at connect. `gracePeriod` covers the moment between olm
/// registering and applying the gateway.
nonisolated struct LockedGatewayWatch {
    static let defaultGracePeriod: TimeInterval = 10

    var gracePeriod: TimeInterval = LockedGatewayWatch.defaultGracePeriod
    private var missingSince: TimeInterval?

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
    /// NSNumber (Bool): the org locks its exit node, which `gatewaySiteResourceId` and
    /// `gatewaySiteIds` name. Absent when unlocked.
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

    enum Failure: Error, Equatable {
        /// An HTTP status outside 2xx (other than the 404 `decodeSettings` accepts).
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

    /// The settings the org manages for the user, or nil when it manages none. A 404 means the
    /// same (servers that predate client settings), as in `APIClient.getMyClientSettings`.
    static func decodeSettings(statusCode: Int, data: Data) throws -> Settings? {
        if statusCode == 404 { return nil }
        let envelope: Envelope<SettingsData> = try decode(statusCode: statusCode, data: data)
        return envelope.data?.settings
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
    /// Fetch the client settings now: an administrator may have changed the lock. Report the
    /// result with `applySettings`.
    case refresh
    /// Look up this exit node's sites in the org's exit node list. Report the result with
    /// `applyLookup`.
    case lookUp(siteResourceId: Int)
    /// Traffic is blocked for this reason; tell the user.
    case notify(ExitNodeLockProblem)
}

/// The tunnel extension's own enforcement of an org's exit node lock, so it holds while the app
/// isn't running (on-demand and Always On starts, an administrator's change while the app is
/// closed).
///
/// While the org locks its exit node, the extension routes all traffic into the tunnel
/// (`blocksOutsideTunnel`, applied by `LockedTunnelRoutes`), whatever olm's gateway state is:
/// WireGuard drops whatever no site's AllowedIPs claim, so traffic is blocked, not sent outside
/// the tunnel, until olm routes through the locked node. On top of that this:
///
/// - selects the locked node again when olm hasn't routed through it for the grace period
///   (`observe`, `selectFinished`), and calls traffic blocked (`notInUse`) after
///   `selectFailuresBeforeNotInUse` failed tries;
/// - follows the server's settings (`applySettings`): a lock that is lifted stops the blocking,
///   one that is added or moved to another node starts it and looks the node up
///   (`applyLookup`), and one the server reports unavailable keeps blocking.
///
/// It never stops the tunnel. A system start (on-demand, Always On) that stopped itself would
/// be started again by the system at once, over and over, with traffic going out directly
/// between tries; staying up and blocking is the fail-closed state. The app, when it runs,
/// disconnects with the reason and turns on-demand off.
nonisolated struct ExitNodeLockEnforcer {
    /// Failed tries to select the locked node, one per grace period, before traffic counts as
    /// blocked (`notInUse`) and the user is told.
    static let selectFailuresBeforeNotInUse = 3
    /// How often to fetch the client settings while all is well, and while blocked or after a
    /// failed fetch.
    static let refreshInterval: TimeInterval = 300
    static let retryInterval: TimeInterval = 60

    /// The org locks its exit node.
    private(set) var locked: Bool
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

    /// From the start options: `locked` with the node they name.
    init(
        locked: Bool, siteResourceId: Int?, siteIds: [Int],
        gracePeriod: TimeInterval = LockedGatewayWatch.defaultGracePeriod
    ) {
        self.locked = locked
        watch = LockedGatewayWatch(gracePeriod: gracePeriod)
        if locked, let siteResourceId, siteResourceId > 0, !siteIds.isEmpty {
            target = ExitNodeLockTarget(siteResourceId: siteResourceId, siteIds: siteIds)
        } else if locked {
            // The app never starts a locked tunnel without the node; refuse to guess.
            problem = .unavailable(reason: nil)
        }
    }

    /// Whether every route goes into the tunnel. True whenever the org locks its exit node,
    /// whether or not olm routes through it yet.
    var blocksOutsideTunnel: Bool { locked }

    /// How long until the next settings fetch.
    var nextRefreshInterval: TimeInterval {
        problem != nil || (locked && target == nil) ? Self.retryInterval : Self.refreshInterval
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
            if problem == .notInUse { problem = nil }
            return []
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

    /// Records a settings fetch: the org's settings, or nil when it manages none.
    mutating func applySettings(_ settings: ExitNodeLockAPI.Settings?) -> [ExitNodeLockAction] {
        guard let settings, settings.exitNodeLocked == true else {
            guard locked else { return [] }
            // The lock was lifted: olm's own routes apply again.
            locked = false
            target = nil
            problem = nil
            pendingLookup = nil
            failedSelects = 0
            selectWhenLive = false
            watch.reset()
            return [.applyRoutes]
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
            if problem?.isServerReported == true {
                // Usable again.
                problem = nil
                failedSelects = 0
                selectWhenLive = true
            }
            return actions
        }
        // Another node, or none known yet: its sites come from the org's exit node list. Until
        // then nothing is selected and traffic stays blocked.
        target = nil
        pendingLookup = resourceId
        return actions + [.lookUp(siteResourceId: resourceId)]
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
        problem = nil
        failedSelects = 0
        selectWhenLive = true
        watch.reset()
        return []
    }

    /// olm moved to another org (an org switch in the app while connected). The lock the
    /// extension knew was the old org's: keep blocking if it did, forget its node, and fetch
    /// the new org's settings.
    mutating func orgChanged() -> [ExitNodeLockAction] {
        target = nil
        problem = nil
        pendingLookup = nil
        failedSelects = 0
        selectWhenLive = false
        watch.reset()
        return [.refresh]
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
}
