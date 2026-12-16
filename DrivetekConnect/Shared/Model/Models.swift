import Foundation

// MARK: - Configuration

struct Config: Codable {
    var dnsOverrideEnabled: Bool?
    var dnsTunnelEnabled: Bool?
    var primaryDNSServer: String?
    var secondaryDNSServer: String?
    var tunnelMTU: Int?
    /// FQDN wildcard patterns (using * and ? wildcards, e.g. "*.proxy.internal") that olm
    /// should check against local records/upstream DNS. Queries for domains that don't match
    /// any pattern are sent directly to the host's system DNS servers instead. Nil/empty means
    /// match every domain (the feature is disabled).
    var matchDomains: [String]?
    /// When enabled, routes for individual resources are not added to the routing table and
    /// their aliases are not resolved, so all traffic is sent through the exit node instead of
    /// directly to resources. Exit node (gateway) routes are unaffected. Matches olm's
    /// TunnelConfig.DisableRoutesAndAliasesOnExitNode.
    var exitNodeTakesPrecedence: Bool?
    /// When set, overrides Sparkle's automatic update check preference.
    var autoUpdateChecksEnabled: Bool?
    /// When set, overrides Sparkle's automatic download/install preference.
    var autoDownloadUpdatesEnabled: Bool?
    /// When set, overrides Sparkle's scheduled check interval (seconds; minimum 3600).
    var updateCheckIntervalSeconds: Int?

    /// Overrides the cookie name the session token is sent and read under. Nil/empty means use
    /// the API client's built-in default ("p_session_token"). Matches Windows' sessionCookieName.
    var sessionCookieName: String?

    /// On-demand: connect on cellular (iOS) or ethernet (macOS).
    var onDemandNonWiFiEnabled: Bool?
    /// On-demand: connect on Wi-Fi.
    var onDemandWiFiEnabled: Bool?
    /// On-demand SSID filter mode when Wi-Fi is enabled.
    var onDemandSSIDOption: OnDemandSSIDOptionKind?
    /// SSIDs for only/except modes.
    var onDemandSSIDs: [String]?

    /// Per-org overrides, keyed by org ID. Precedence when connecting to an org: server
    /// settings, then its entry here, then the global settings above.
    var orgs: [String: OrgConfig]?

    enum CodingKeys: String, CodingKey {
        case dnsOverrideEnabled
        case dnsTunnelEnabled
        case primaryDNSServer
        case secondaryDNSServer
        case tunnelMTU
        case matchDomains = "dnsMatchDomains"
        case exitNodeTakesPrecedence
        case autoUpdateChecksEnabled
        case autoDownloadUpdatesEnabled
        case updateCheckIntervalSeconds
        case onDemandNonWiFiEnabled
        case onDemandWiFiEnabled
        case onDemandSSIDOption
        case onDemandSSIDs
        case sessionCookieName
        case orgs
    }
}

/// The `orgs` section of drivetek-connect.json: the settings of `Config` that can be set per org, plus
/// `exitNodeResourceId`. An exit node only means something within one org, so it has no global
/// equivalent.
struct OrgConfig: Codable {
    var dnsOverrideEnabled: Bool?
    var dnsTunnelEnabled: Bool?
    var primaryDNSServer: String?
    var secondaryDNSServer: String?
    var tunnelMTU: Int?
    var matchDomains: [String]?
    var exitNodeTakesPrecedence: Bool?
    var exitNodeResourceId: Int?

    enum CodingKeys: String, CodingKey {
        case dnsOverrideEnabled
        case dnsTunnelEnabled
        case primaryDNSServer
        case secondaryDNSServer
        case tunnelMTU
        case matchDomains = "dnsMatchDomains"
        case exitNodeTakesPrecedence
        case exitNodeResourceId
    }

    /// Whether any of the settings the user can switch between all organizations and this org's
    /// own are set here.
    var hasOwnSettings: Bool {
        dnsOverrideEnabled != nil || dnsTunnelEnabled != nil || primaryDNSServer != nil
            || secondaryDNSServer != nil || tunnelMTU != nil || exitNodeTakesPrecedence != nil
    }

    var isEmpty: Bool {
        dnsOverrideEnabled == nil && dnsTunnelEnabled == nil && primaryDNSServer == nil
            && secondaryDNSServer == nil && tunnelMTU == nil && matchDomains == nil
            && exitNodeTakesPrecedence == nil && exitNodeResourceId == nil
    }
}

/// The server's GET /org/:orgId/my-client-settings response. A nil field isn't managed by the
/// server.
struct ClientSettings: Codable, Hashable {
    var overrideDns: Bool?
    var mtu: Int?
    var tunnelDns: Bool?
    var primaryDns: String?
    var secondaryDns: String?
    var exitNodeTakesPrecedence: Bool?
    var exitNodeSiteResourceId: Int?
    var exitNodeLocked: Bool?
    /// Drivetek's server only (a stock server never sends them): true, with a reason, when the
    /// locked node can't be used. See `ExitNodeLockProblem`.
    var exitNodeLockUnavailable: Bool?
    var exitNodeLockUnavailableReason: String?
    var matchDomains: [String]?
    var preferLocalRoutes: Bool?

    /// The exit node the server forces, or nil if it forces none.
    var lockedExitNode: Int? {
        exitNodeLocked == true ? exitNodeSiteResourceId : nil
    }

    /// The upstream DNS servers are managed together, since they form one list.
    var managesUpstreamDNS: Bool {
        primaryDns != nil || secondaryDns != nil
    }
}

struct MyClientSettingsResponse: Codable {
    let settings: ClientSettings?
}

// MARK: - Exit node lock

/// Why the exit node an organization locks can't be used. The tunnel must not come up (or must
/// come down) rather than route without it: a lock fails closed.
enum ExitNodeLockProblem: Equatable {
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

    /// Title of the alert or notification that shows `message`.
    static let title = "Exit Node Unavailable"

    /// What the user is told. The app has no string catalog yet; this is its English text, as
    /// elsewhere.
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

    /// The problem the server's settings report on their own, before any lookup: a lock it says
    /// is unavailable, or a lock without a node (malformed; refused as well rather than run
    /// unlocked).
    static func from(_ server: ClientSettings?) -> ExitNodeLockProblem? {
        guard let server, server.exitNodeLocked == true else { return nil }
        if server.exitNodeLockUnavailable == true {
            return .unavailable(reason: server.exitNodeLockUnavailableReason)
        }
        if server.exitNodeSiteResourceId == nil { return .unavailable(reason: nil) }
        return nil
    }
}

/// What to do about the exit node when connecting.
enum ExitNodePlan: Equatable {
    /// Route all traffic through this node.
    case use(SiteResource)
    /// Connect without an exit node.
    case noExitNode
    /// Don't connect: the org locks an exit node that can't be used.
    case refuse(ExitNodeLockProblem)

    /// The exit node an org connects with: one the server locks always wins; next the user's
    /// own selection, then the org's section of drivetek-connect.json, and last the server's
    /// default.
    static func preferredNode(server: ClientSettings?, saved: Int?, orgNode: Int?) -> Int? {
        server?.lockedExitNode ?? saved ?? orgNode ?? server?.exitNodeSiteResourceId
    }

    /// Whether `decide` needs the org's exit node list.
    static func needsList(server: ClientSettings?, saved: Int?, orgNode: Int?) -> Bool {
        ExitNodeLockProblem.from(server) == nil
            && preferredNode(server: server, saved: saved, orgNode: orgNode) != nil
    }

    /// Decides the exit node to connect with. `gateways` is the org's exit node list
    /// (`listGatewayResources`, which keeps only enabled ones with sites), or nil when it
    /// couldn't be fetched.
    ///
    /// A locked node is the only one used: when the server reports it unavailable, when it
    /// isn't listed, or when there is no list, the plan is to refuse. Neither the user's saved
    /// choice, the org's drivetek-connect.json section nor "no exit node" can stand in for it.
    /// Without a lock a node that can't be found is skipped, as before.
    static func decide(
        server: ClientSettings?, saved: Int?, orgNode: Int?, gateways: [SiteResource]?
    ) -> ExitNodePlan {
        if let problem = ExitNodeLockProblem.from(server) { return .refuse(problem) }

        if let locked = server?.lockedExitNode {
            guard let gateways else { return .refuse(.lookupFailed) }
            guard
                let gateway = gateways.first(where: {
                    $0.siteResourceId == locked && $0.enabled && !$0.siteIds.isEmpty
                })
            else { return .refuse(.notListed) }
            return .use(gateway)
        }

        guard let resourceId = preferredNode(server: server, saved: saved, orgNode: orgNode),
            let gateway = gateways?.first(where: { $0.siteResourceId == resourceId })
        else { return .noExitNode }
        return .use(gateway)
    }
}

/// Notices when olm, while connected, isn't routing through the locked exit node: the server
/// cleared the gateway (it pushes that when a node is disabled, loses its sites or access), or
/// olm couldn't establish it at connect. `gracePeriod` covers the moment between olm
/// registering and applying the gateway.
struct LockedGatewayWatch {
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

/// Thrown while building the tunnel's options when the org locks an exit node that can't be
/// used.
struct ExitNodeLockError: Error {
    let problem: ExitNodeLockProblem
}

/// Where a change to a setting that can differ per org is saved.
enum SettingsScope {
    case global
    case org
}

// MARK: - Account Types

struct Account: Identifiable, Codable, Hashable {
    struct OrgSettings: Codable, Hashable {
        var exitNodeResourceId: Int? = nil
        /// The settings the org's server manages for this user, as last fetched from it.
        /// Refreshed on every connect and when Settings opens; only kept here so they still
        /// apply if the server can't be reached.
        var serverSettings: ClientSettings? = nil

        var isEmpty: Bool {
            exitNodeResourceId == nil && serverSettings == nil
        }
    }

    var id: String { userId }

    let userId: String
    let hostname: String
    let email: String
    var orgId: String
    var username: String?
    var name: String?
    var orgSettings: [String: OrgSettings]? = nil
}

extension Account {
    var displayName: String {
        if !email.isEmpty {
            return email
        }
        if let name = name, !name.isEmpty {
            return name
        }
        if let username = username, !username.isEmpty {
            return username
        }
        return "Account"
    }
}

struct AccountStore: Codable {
    var activeUserId: String
    var accounts: [String: Account]

    init(activeUserId: String = "", accounts: [String: Account] = [:]) {
        self.accounts = accounts
        self.activeUserId = activeUserId
    }
}

// MARK: - API Response Types

struct APIResponse<T: Codable>: Codable {
    let data: T?
    let success: Bool?
    let error: Bool?
    let message: String?
    let status: Int?
    let stack: String?
}

// MARK: - Authentication

struct LoginRequest: Codable {
    let email: String
    let password: String
    let code: String?
}

struct LoginResponse: Codable {
    let codeRequested: Bool?
    let emailVerificationRequired: Bool?
    let useSecurityKey: Bool?
    let twoFactorSetupRequired: Bool?
}

struct DeviceAuthStartRequest: Codable {
    let applicationName: String
    let deviceName: String?
}

struct DeviceAuthStartResponse: Codable {
    let code: String
    let expiresInSeconds: Int64
}

struct DeviceAuthPollResponse: Codable {
    let verified: Bool
    let message: String?
    let token: String?
}

// MARK: - User

struct User: Codable {
    let userId: String
    let email: String
    let username: String?
    let name: String?
    let type: String?
    let twoFactorEnabled: Bool?
    let emailVerified: Bool?
    let serverAdmin: Bool?
    let idpName: String?
    let idpId: Int?
}

extension User {
    var displayName: String {
        if !email.isEmpty {
            return email
        }
        if let name = name, !name.isEmpty {
            return name
        }
        if let username = username, !username.isEmpty {
            return username
        }
        return "User"
    }
}

// MARK: - Organizations

struct Organization: Codable {
    let orgId: String
    let name: String
    let isOwner: Bool?
}

struct Org: Codable {
    let orgId: String
    let name: String
    // Add other Org fields as needed based on server schema
}

struct GetOrgResponse: Codable {
    let org: Org
}

struct ListUserOrgsResponse: Codable {
    let orgs: [Organization]
    let pagination: Pagination?
}

// MARK: - Organization Access Policy

struct MaxSessionLengthPolicy: Codable {
    let compliant: Bool
    let maxSessionLengthHours: Float
    let sessionAgeHours: Float
}

struct PasswordAgePolicy: Codable {
    let compliant: Bool
    let maxPasswordAgeDays: Float
    let passwordAgeDays: Float
}

struct OrgAccessPolicies: Codable {
    let requiredTwoFactor: Bool?
    let maxSessionLength: MaxSessionLengthPolicy?
    let passwordAge: PasswordAgePolicy?
}

struct CheckOrgUserAccessResponse: Codable {
    let allowed: Bool
    let error: String?
    let policies: OrgAccessPolicies?
}

// MARK: - Client

struct GetClientResponse: Codable {
    let siteIds: [Int]
    let clientId: Int
    let orgId: String
    let exitNodeId: Int?
    let userId: String?
    let name: String
    let pubKey: String?
    let olmId: String?
    let subnet: String
    let megabytesIn: Int?
    let megabytesOut: Int?
    let lastBandwidthUpdate: String?
    let lastPing: Int?
    let type: String
    let online: Bool
    let lastHolePunch: Int?
}

struct Pagination: Codable {
    let total: Int?
    let limit: Int?
    let offset: Int?
}

// MARK: - OLM

struct Olm: Codable {
    let olmId: String
    let userId: String
    let name: String?
    let secret: String?
    let blocked: Bool?
}

struct CreateOlmRequest: Codable {
    let name: String
}

struct CreateOlmResponse: Codable {
    let olmId: String
    let secret: String
}

struct RecoverOlmRequest: Codable {
    let platformFingerprint: String
}

struct RecoverOlmResponse: Codable {
    let olmId: String
    let secret: String
}

// MARK: - Fingerprint/Posture Checks

struct Fingerprint: Codable {
    let username: String
    let hostname: String
    let platform: String
    let osVersion: String
    let kernelVersion: String
    let arch: String
    let deviceModel: String
    let serialNumber: String
    let platformFingerprint: String
}

struct Postures: Codable {
    let autoUpdatesEnabled: Bool
    let biometricsEnabled: Bool
    let diskEncrypted: Bool
    let firewallEnabled: Bool
    let tpmAvailable: Bool

    let macosSipEnabled: Bool
    let macosGatekeeperEnabled: Bool
    let macosFirewallStealthMode: Bool
}

// MARK: - Tunnel Status

enum TunnelStatus: String, CaseIterable {
    case disconnected = "Disconnected"
    case starting = "Starting..."
    case registering = "Registering..."
    case connected = "Connected"

    var displayText: String {
        // Remove ellipsis from loading states for cleaner display
        switch self {
        case .starting:
            return "Starting"
        case .registering:
            return "Registering"
        default:
            return self.rawValue
        }
    }
}

// MARK: - Socket API

struct SocketStatusError: Codable, Equatable {
    let code: String
    let message: String
}

struct SocketStatusResponse: Codable, Equatable {
    let status: String?
    let connected: Bool
    let terminated: Bool
    let tunnelIP: String?
    let version: String?
    let agent: String?
    let peers: [String: SocketPeer]?
    let registered: Bool?
    let orgId: String?
    let networkSettings: NetworkSettings?
    let error: SocketStatusError?
    let exitNode: ExitNodeStatus?
    /// Whether all traffic is routed through a gateway (exit node), the gateway site resource
    /// it was selected from, and the sites currently in use for it.
    let gatewayActive: Bool?
    let gatewaySiteResourceId: Int?
    let gatewaySiteIds: [Int]?
    /// DNS block page state; present only while the org blocks domains that get a block page.
    let blockPage: BlockPageStatus?
}

/// Whether browsers opening a blocked domain see the server's block page. Over HTTPS that needs
/// the system to trust this device's block page certificate authority, which the macOS app
/// installs with the user's approval (see BlockPageTrustManager).
struct BlockPageStatus: Codable, Equatable {
    /// Blocked domains go to the block page; when false their lookups fail instead.
    let active: Bool
    /// The system trusts the block page CA.
    let trusted: Bool
    let caPath: String?
    /// Why the block page is off, if it is.
    let error: String?
    /// The CA exists but is not trusted yet, so installing it would turn the block page on.
    let needsTrust: Bool?
}

struct SocketPeer: Codable, Equatable {
    let siteId: Int?
    let name: String?
    let connected: Bool?
    let rtt: Int64?  // nanoseconds
    let lastSeen: String?
    let endpoint: String?
    let isRelay: Bool?
    let isLocal: Bool?
}

// ExitNodeStatus represents the connectivity status of the client's own exit
// node connection (used for site resources hosted on the exit node).
struct ExitNodeStatus: Codable, Equatable {
    let connected: Bool
    let rtt: Int64?  // nanoseconds
    let lastSeen: String?
    let endpoint: String?
}

struct SiteStatusItem: Identifiable, Equatable {
    let id: String
    let name: String
    let connected: Bool
    let endpoint: String?
    let lastSeen: String?
    /// "Local", "Relay", or "Direct". Nil when the status payload has no connection flags.
    let connection: String?
    /// `exitNodeInUse` when the site backs the exit node (gateway) all traffic is routed
    /// through now, `exitNodeAvailable` when it backs one of `exitNodes` that could be
    /// selected, and nil when it backs none (and for the Server row).
    let exitNode: String?

    static let exitNodeInUse = "In use"
    static let exitNodeAvailable = "Available"

    /// The sites in `status`. Pass the org's exit nodes to label the sites that back one.
    static func list(
        from status: SocketStatusResponse, exitNodes: [SiteResource] = []
    ) -> [SiteStatusItem] {
        var items: [SiteStatusItem] = []
        if let exitNode = status.exitNode {
            items.append(
                SiteStatusItem(
                    id: "exit-node",
                    name: "Server",
                    connected: exitNode.connected,
                    endpoint: exitNode.endpoint,
                    lastSeen: exitNode.lastSeen,
                    connection: nil,
                    exitNode: nil
                )
            )
        }
        let gatewaySiteIds: Set<Int> = status.gatewayActive == true ? Set(status.gatewaySiteIds ?? []) : []
        let exitNodeSiteIds = Set(exitNodes.flatMap(\.siteIds))
        if let peers = status.peers {
            for key in peers.keys.sorted() {
                guard let peer = peers[key] else { continue }
                items.append(
                    SiteStatusItem(
                        id: key,
                        name: peer.name ?? "Unknown",
                        connected: peer.connected ?? false,
                        endpoint: peer.endpoint,
                        lastSeen: peer.lastSeen,
                        connection: connectionLabel(isLocal: peer.isLocal, isRelay: peer.isRelay),
                        exitNode: exitNodeLabel(
                            siteId: peer.siteId, inUse: gatewaySiteIds, available: exitNodeSiteIds)
                    )
                )
            }
        }
        return items
    }

    static func exitNodeLabel(siteId: Int?, inUse: Set<Int>, available: Set<Int>) -> String? {
        guard let siteId else { return nil }
        if inUse.contains(siteId) {
            return exitNodeInUse
        }
        if available.contains(siteId) {
            return exitNodeAvailable
        }
        return nil
    }

    static func connectionLabel(isLocal: Bool?, isRelay: Bool?) -> String {
        if isLocal == true {
            return "Local"
        }
        if isRelay == true {
            return "Relay"
        }
        return "Direct"
    }
}

extension SocketStatusResponse {
    /// Summarizes the exit node the same way the Windows status does: "Off", or "Active"
    /// followed by the exit node's name in parentheses when it is among `exitNodes`.
    func gatewayLabel(exitNodes: [SiteResource]) -> String {
        guard gatewayActive == true else { return "Off" }
        if let id = gatewaySiteResourceId,
            let name = exitNodes.first(where: { $0.siteResourceId == id })?.name
        {
            return "Active (\(name))"
        }
        return "Active"
    }
}

struct NetworkSettings: Codable, Equatable {
    let tunnelRemoteAddress: String?
    let mtu: Int?
    let dnsServers: [String]?
    let ipv4Addresses: [String]?
    let ipv4SubnetMasks: [String]?
    let ipv4IncludedRoutes: [IPv4Route]?
    let ipv4ExcludedRoutes: [IPv4Route]?
    let ipv6Addresses: [String]?
    let ipv6NetworkPrefixes: [String]?
    let ipv6IncludedRoutes: [IPv6Route]?
    let ipv6ExcludedRoutes: [IPv6Route]?

    enum CodingKeys: String, CodingKey {
        case tunnelRemoteAddress = "tunnel_remote_address"
        case mtu
        case dnsServers = "dns_servers"
        case ipv4Addresses = "ipv4_addresses"
        case ipv4SubnetMasks = "ipv4_subnet_masks"
        case ipv4IncludedRoutes = "ipv4_included_routes"
        case ipv4ExcludedRoutes = "ipv4_excluded_routes"
        case ipv6Addresses = "ipv6_addresses"
        case ipv6NetworkPrefixes = "ipv6_network_prefixes"
        case ipv6IncludedRoutes = "ipv6_included_routes"
        case ipv6ExcludedRoutes = "ipv6_excluded_routes"
    }
}

struct IPv4Route: Codable, Equatable {
    let destinationAddress: String
    let subnetMask: String?
    let gatewayAddress: String?
    let isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case destinationAddress = "destination_address"
        case subnetMask = "subnet_mask"
        case gatewayAddress = "gateway_address"
        case isDefault = "is_default"
    }
}

struct IPv6Route: Codable, Equatable {
    let destinationAddress: String
    let networkPrefixLength: Int?
    let gatewayAddress: String?
    let isDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case destinationAddress = "destination_address"
        case networkPrefixLength = "network_prefix_length"
        case gatewayAddress = "gateway_address"
        case isDefault = "is_default"
    }
}

struct SocketExitResponse: Codable {
    let status: String
}

struct SocketSwitchOrgRequest: Codable {
    let orgId: String
    
    enum CodingKeys: String, CodingKey {
        case orgId = "org_id"
    }
}

struct SocketSwitchOrgResponse: Codable {
    let status: String
}

struct UpdateMetadataResponse: Codable {
    let status: String
}

struct SocketSelectGatewayRequest: Codable {
    let siteResourceId: Int
    let siteIds: [Int]
}

struct SocketGatewayResponse: Codable {
    let status: String
}

// MARK: - Gateway (Exit Node) Resources

/// A site resource as returned by GET /org/:orgId/site-resources. Only the fields the exit node
/// picker needs are modeled. Gateway-mode resources are what the app calls exit nodes.
struct SiteResource: Codable, Identifiable, Equatable {
    var id: Int { siteResourceId }

    let siteResourceId: Int
    let niceId: String
    let name: String
    let mode: String
    let enabled: Bool
    let siteIds: [Int]
}

struct ListSiteResourcesResponse: Codable {
    let siteResources: [SiteResource]
}

// MARK: - Server Info

struct ServerInfo: Codable {
    let version: String
    let supporterStatusValid: Bool
    let build: String  // "oss" | "enterprise" | "saas"
    let enterpriseLicenseValid: Bool
    let enterpriseLicenseType: String?
}

// MARK: - Resource Launcher

struct LauncherLabel: Codable, Equatable, Hashable {
    let labelId: Int
    let name: String
    let color: String
}

struct LauncherSiteInfo: Codable, Equatable, Hashable, Identifiable {
    var id: Int { siteId }

    let siteId: Int
    let name: String
    let niceId: String
    let type: String
    let online: Bool?
}

/// A resource from the launcher API. `resourceType` is "site" for private resources and
/// "public" for public ones.
struct LauncherResource: Codable, Equatable, Identifiable {
    var id: String { launcherResourceKey }

    let launcherResourceKey: String
    let resourceType: String
    let resourceId: Int
    let siteResourceId: Int?
    let niceId: String
    let name: String
    let accessDisplay: String
    let accessCopyValue: String
    let accessUrl: String?
    let enabled: Bool
    let mode: String
    /// Private resources only, and missing from older servers.
    let alias: String?
    /// "push" means SSH takes no user prefix. Missing from older servers.
    let pamMode: String?
    let labels: [LauncherLabel]
    let sites: [LauncherSiteInfo]

    var isPrivate: Bool { resourceType == "site" }

    /// The command that opens an SSH session to this resource, as the web launcher shows it:
    /// `drivetek-connect ssh [user@]<alias or identifier>` (the Drivetek Connect CLI). Nil unless
    /// it's an SSH resource.
    var sshCommand: String? {
        guard mode == "ssh" else { return nil }
        let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = (alias?.isEmpty == false ? alias : nil) ?? niceId
        return "drivetek-connect ssh " + (pamMode == "push" ? target : "user@\(target)")
    }

    /// Exit nodes route all traffic, so they have no address of their own.
    var isExitNode: Bool { mode == "gateway" }

    /// The address to show, or nil when there's none.
    var displayAddress: String? {
        if isExitNode { return "Routes all traffic" }
        return accessDisplay.isEmpty ? nil : accessDisplay
    }

    /// A web link to open in the browser. Other kinds of address are only copied.
    var browserURL: URL? {
        guard let accessUrl, let url = URL(string: accessUrl),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    /// Sites as listed in the details: online first, then by name.
    var sitesForDisplay: [LauncherSiteInfo] {
        sites.sorted { a, b in
            let aOnline = a.online == true
            let bOnline = b.online == true
            if aOnline != bOnline { return aOnline }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    var onlineSiteCount: Int {
        sites.filter { $0.online == true }.count
    }

    /// "3 Sites · 2 Online", or "Sites" when there are none.
    var sitesSummary: String {
        guard !sites.isEmpty else { return "Sites" }
        let noun = sites.count == 1 ? "1 Site" : "\(sites.count) Sites"
        return "\(noun) · \(onlineSiteCount) Online"
    }

    /// This resource as an exit node to select, or nil if it isn't one. The org's exit node
    /// list (`available`) is what the picker connects with; the launcher's copy of the
    /// resource stands in only until that list has loaded.
    func exitNode(in available: [SiteResource]) -> SiteResource? {
        guard isExitNode, let siteResourceId else { return nil }
        return available.first(where: { $0.siteResourceId == siteResourceId })
            ?? SiteResource(
                siteResourceId: siteResourceId, niceId: niceId, name: name, mode: mode,
                enabled: enabled, siteIds: sites.map(\.siteId))
    }
}

struct LauncherPagination: Codable, Equatable {
    let total: Int
    let page: Int
    let pageSize: Int
}

struct ListLauncherResourcesResponse: Codable {
    let resources: [LauncherResource]
    let pagination: LauncherPagination
}
