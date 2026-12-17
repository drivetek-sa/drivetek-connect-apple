// Tests for the exit node lock decisions: ExitNodePlan and ExitNodeLockCache in
// DrivetekConnect/Shared/Model/Models.swift; ExitNodeLockRule, ExitNodeLockProblem,
// LockedGatewayWatch, the API decoding and redirect policy, the tunnel extension's
// ExitNodeLockEnforcer and its refresh spacing in
// DrivetekConnect/Shared/Model/ExitNodeLockEnforcement.swift; and the forced routes in
// PacketTunnel/Shared/LockedTunnelRoutes.swift. The project has no XCTest target, so
// scripts/test-exit-node-lock.sh compiles this file with those and runs it on a Mac.

import Foundation
import NetworkExtension

var failures = 0

func check(_ condition: @autoclosure () -> Bool, _ name: String, line: Int = #line) {
    if condition() {
        print("ok   \(name)")
    } else {
        failures += 1
        print("FAIL \(name) (main.swift:\(line))")
    }
}

func gateway(_ id: Int, siteIds: [Int]? = nil, enabled: Bool = true) -> SiteResource {
    SiteResource(
        siteResourceId: id, niceId: "gw-\(id)", name: "Gateway \(id)", mode: "gateway",
        enabled: enabled, siteIds: siteIds ?? [id * 10])
}

func settings(_ json: String) -> ClientSettings? {
    try! JSONDecoder().decode(MyClientSettingsResponse.self, from: Data(json.utf8)).settings
}

let listed = [gateway(10), gateway(20), gateway(30)]
let locked = settings(#"{"settings":{"exitNodeSiteResourceId":10,"exitNodeLocked":true}}"#)
let unlocked = settings(#"{"settings":{"exitNodeSiteResourceId":10,"exitNodeLocked":false}}"#)

// Decoding: the new fields, and unknown fields still decode.
let flagged = settings(
    #"{"settings":{"exitNodeSiteResourceId":10,"exitNodeLocked":true,"exitNodeLockUnavailable":true,"exitNodeLockUnavailableReason":"noAccess","somethingNew":1}}"#
)
check(flagged?.exitNodeLockUnavailable == true, "decodes exitNodeLockUnavailable")
check(flagged?.exitNodeLockUnavailableReason == "noAccess", "decodes exitNodeLockUnavailableReason")
check(ExitNodeLockProblem.from(flagged) == .unavailable(reason: "noAccess"), "flag is a problem")
check(locked?.exitNodeLockUnavailable == nil, "a stock server sends no flag")
check(ExitNodeLockProblem.from(locked) == nil, "a lock without the flag is no problem by itself")

// Locked and usable: the locked node only, whatever was saved.
check(
    ExitNodePlan.decide(server: locked, saved: 20, orgNode: 30, gateways: listed) == .use(gateway(10)),
    "locked and usable routes through the locked node")

// Locked and unavailable: refuse with the server's reason, without needing a lookup.
check(
    ExitNodePlan.decide(server: flagged, saved: 20, orgNode: 30, gateways: listed)
        == .refuse(.unavailable(reason: "noAccess")),
    "locked and unavailable refuses with the reason")
check(!ExitNodePlan.needsList(server: flagged, saved: 20, orgNode: 30), "unavailable needs no lookup")

// Locked but unusable here: refuse.
check(
    ExitNodePlan.decide(server: locked, saved: 20, orgNode: 30, gateways: [gateway(20), gateway(30)])
        == .refuse(.notListed),
    "locked node not listed refuses")
check(
    ExitNodePlan.decide(server: locked, saved: nil, orgNode: nil, gateways: [gateway(10, siteIds: [])])
        == .refuse(.notListed),
    "locked node without sites refuses")
check(
    ExitNodePlan.decide(server: locked, saved: nil, orgNode: nil, gateways: [gateway(10, enabled: false)])
        == .refuse(.notListed),
    "disabled locked node refuses")
check(
    ExitNodePlan.decide(server: locked, saved: 20, orgNode: 30, gateways: nil) == .refuse(.lookupFailed),
    "locked node without a list refuses")
check(
    ExitNodePlan.decide(
        server: settings(#"{"settings":{"exitNodeLocked":true}}"#), saved: 20, orgNode: 30,
        gateways: listed) == .refuse(.unavailable(reason: nil)),
    "a lock without a node refuses")

// A saved choice never bypasses a lock.
check(
    ExitNodePlan.preferredNode(server: locked, saved: 20, orgNode: 30) == 10,
    "the locked node is preferred over saved and org choices")
if case .refuse = ExitNodePlan.decide(
    server: locked, saved: 20, orgNode: 30, gateways: [gateway(20), gateway(30)])
{
    check(true, "saved choice doesn't bypass the lock")
} else {
    check(false, "saved choice doesn't bypass the lock")
}

// Unlocked and unmanaged: as before.
check(
    ExitNodePlan.decide(server: unlocked, saved: nil, orgNode: nil, gateways: listed) == .use(gateway(10)),
    "unlocked default applies")
check(
    ExitNodePlan.decide(server: unlocked, saved: nil, orgNode: 30, gateways: listed) == .use(gateway(30)),
    "org section beats the default")
check(
    ExitNodePlan.decide(server: unlocked, saved: 20, orgNode: 30, gateways: listed) == .use(gateway(20)),
    "saved choice beats the org section")
check(
    ExitNodePlan.decide(server: unlocked, saved: 40, orgNode: nil, gateways: listed) == .noExitNode,
    "a node that is gone is skipped")
check(
    ExitNodePlan.decide(server: unlocked, saved: 20, orgNode: 30, gateways: nil) == .noExitNode,
    "a failed lookup connects without one")
check(
    ExitNodePlan.decide(server: nil, saved: 20, orgNode: nil, gateways: listed) == .use(gateway(20)),
    "unmanaged uses the saved choice")
check(
    ExitNodePlan.decide(server: nil, saved: nil, orgNode: nil, gateways: listed) == .noExitNode,
    "nothing chosen, no exit node")
check(!ExitNodePlan.needsList(server: nil, saved: nil, orgNode: nil), "nothing chosen needs no lookup")
check(ExitNodeLockProblem.from(unlocked) == nil, "unlocked is no problem")

// Messages: each known reason, and unknown reasons as the generic one.
let generic = ExitNodeLockProblem.unavailable(reason: nil).message
check(
    ExitNodeLockProblem.unavailable(reason: "somethingNew").message == generic,
    "unknown reason is generic")
for reason in ["notGateway", "disabled", "noSites", "noAccess"] {
    check(ExitNodeLockProblem.unavailable(reason: reason).message != generic, "\(reason) has its message")
}
check(ExitNodeLockProblem.notInUse.message != generic, "notInUse has its message")
check(
    ExitNodeLockProblem.unavailable(reason: "disabled").refusesConnect
        && ExitNodeLockProblem.notListed.refusesConnect
        && !ExitNodeLockProblem.lookupFailed.refusesConnect
        && !ExitNodeLockProblem.settingsUnknown.refusesConnect
        && !ExitNodeLockProblem.notInUse.refusesConnect,
    "Connect refuses only what the server reports; failed checks start a blocking tunnel")

// MARK: - The lock rule (ExitNodeLockRule), shared by every app

check(ExitNodeLockRule.state(after: .answered(locked: false), known: true) == false, "rule: 2xx unlocked lifts a known lock")
check(ExitNodeLockRule.state(after: .answered(locked: true), known: false) == true, "rule: 2xx locked locks")
check(ExitNodeLockRule.state(after: .answered(locked: false), known: nil) == false, "rule: 2xx unlocked, nothing known")
check(ExitNodeLockRule.state(after: .noSettingsRoute, known: true) == true, "rule: a 404 keeps a known lock")
check(ExitNodeLockRule.state(after: .noSettingsRoute, known: false) == false, "rule: a 404 keeps unlocked")
check(ExitNodeLockRule.state(after: .noSettingsRoute, known: nil) == false, "rule: route-not-found 404, nothing known: unlocked")
check(ExitNodeLockRule.state(after: .failed, known: true) == true, "rule: a failure keeps a known lock")
check(ExitNodeLockRule.state(after: .failed, known: false) == false, "rule: a failure keeps unlocked")
check(ExitNodeLockRule.state(after: .failed, known: nil) == nil, "rule: a failure, nothing known: unknown")
check(
    ExitNodeLockRule.blocks(nil) && ExitNodeLockRule.blocks(true) && !ExitNodeLockRule.blocks(false),
    "rule: unknown blocks like a lock")

// The app's kept settings (ExitNodeLockCache).
check(ExitNodeLockCache.known(cached: nil, fetched: false) == nil, "app: never fetched is unknown")
check(ExitNodeLockCache.known(cached: nil, fetched: true) == false, "app: fetched, manages none: unlocked")
check(ExitNodeLockCache.known(cached: unlocked, fetched: false) == false, "app: kept unlocked settings")
check(ExitNodeLockCache.known(cached: locked, fetched: true) == true, "app: kept lock")
check(
    ExitNodeLockCache.update(after: .noSettingsRoute, cached: locked, fetched: true) == .keep,
    "app: a route-not-found 404 never lifts a kept lock")
check(
    ExitNodeLockCache.update(after: .noSettingsRoute, cached: nil, fetched: false) == .store(nil),
    "app: a route-not-found 404 with nothing kept means none")
check(
    ExitNodeLockCache.update(after: .noSettingsRoute, cached: unlocked, fetched: true) == .store(nil),
    "app: a route-not-found 404 over unlocked settings means none")
check(
    ExitNodeLockCache.update(after: .answered(nil), cached: locked, fetched: true) == .store(nil),
    "app: a 2xx without settings lifts the lock")
check(
    ExitNodeLockCache.update(after: .answered(unlocked), cached: locked, fetched: true) == .store(unlocked),
    "app: a 2xx unlocked lifts the lock")

// The watch: fires once after the grace period, starts over when the node is back.
var watch = LockedGatewayWatch(gracePeriod: 10)
check(!watch.observe(now: 0, live: true, lockedId: 10, gatewayActive: true, gatewayId: 10), "in use")
check(!watch.observe(now: 0, live: false, lockedId: 10, gatewayActive: false, gatewayId: nil), "not live")
check(!watch.observe(now: 0, live: true, lockedId: nil, gatewayActive: false, gatewayId: nil), "not locked")
check(!watch.observe(now: 1, live: true, lockedId: 10, gatewayActive: false, gatewayId: nil), "grace starts")
check(!watch.observe(now: 5, live: true, lockedId: 10, gatewayActive: true, gatewayId: 20), "other node, in grace")
check(watch.observe(now: 11, live: true, lockedId: 10, gatewayActive: false, gatewayId: nil), "fires after grace")
check(!watch.observe(now: 12, live: true, lockedId: 10, gatewayActive: false, gatewayId: nil), "fires once")
var again = LockedGatewayWatch(gracePeriod: 10)
_ = again.observe(now: 0, live: true, lockedId: 10, gatewayActive: false, gatewayId: nil)
_ = again.observe(now: 9, live: true, lockedId: 10, gatewayActive: true, gatewayId: 10)
check(!again.observe(now: 15, live: true, lockedId: 10, gatewayActive: false, gatewayId: nil), "starts over")
check(again.observe(now: 25, live: true, lockedId: 10, gatewayActive: false, gatewayId: nil), "fires again")

// MARK: - The extension: forced routes (LockedTunnelRoutes)

let blocking = LockedTunnelRoutes.blockingSettings()
check(LockedTunnelRoutes.routesEverything(blocking), "blocking settings route everything")
check(blocking.dnsSettings == nil, "blocking settings carry no DNS")
check(
    blocking.ipv4Settings.map(LockedTunnelRoutes.isPlaceholder) == true
        && blocking.ipv6Settings.map(LockedTunnelRoutes.isPlaceholder) == true,
    "blocking settings use the placeholder addresses")

// olm without a gateway: its address and resource routes, no default route, no IPv6.
let olmSettings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
let olmIPv4 = NEIPv4Settings(addresses: ["100.90.128.5"], subnetMasks: ["255.255.255.255"])
olmIPv4.includedRoutes = [NEIPv4Route(destinationAddress: "10.0.0.0", subnetMask: "255.255.0.0")]
olmIPv4.excludedRoutes = [NEIPv4Route(destinationAddress: "203.0.113.7", subnetMask: "255.255.255.255")]
olmSettings.ipv4Settings = olmIPv4
olmSettings.dnsSettings = NEDNSSettings(servers: ["100.96.128.1"])
check(!LockedTunnelRoutes.routesEverything(olmSettings), "olm without a gateway leaves the default routes out")
LockedTunnelRoutes.enforce(on: olmSettings)
check(LockedTunnelRoutes.routesEverything(olmSettings), "locked: both default routes added")
check(olmSettings.ipv4Settings?.addresses == ["100.90.128.5"], "locked: olm's address kept")
check(olmSettings.ipv4Settings?.includedRoutes?.count == 2, "locked: olm's resource route kept")
check(olmSettings.ipv4Settings?.excludedRoutes?.count == 1, "locked: olm's excluded routes kept")
check(olmSettings.dnsSettings?.servers == ["100.96.128.1"], "locked: olm's DNS kept")
check(
    olmSettings.ipv6Settings.map(LockedTunnelRoutes.isPlaceholder) == true,
    "locked: IPv6 carried by the placeholder address")
LockedTunnelRoutes.enforce(on: olmSettings)
check(
    olmSettings.ipv4Settings?.includedRoutes?.filter(LockedTunnelRoutes.isDefault).count == 1
        && olmSettings.ipv6Settings?.includedRoutes?.filter(LockedTunnelRoutes.isDefault).count == 1,
    "enforcing twice adds no second default route")

// olm with the gateway active already has the IPv4 default route.
let gatewaySettings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
let gatewayIPv4 = NEIPv4Settings(addresses: ["100.90.128.5"], subnetMasks: ["255.255.255.255"])
gatewayIPv4.includedRoutes = [NEIPv4Route.default()]
gatewaySettings.ipv4Settings = gatewayIPv4
LockedTunnelRoutes.enforce(on: gatewaySettings)
check(
    gatewaySettings.ipv4Settings?.includedRoutes?.count == 1
        && LockedTunnelRoutes.routesEverything(gatewaySettings),
    "gateway active: IPv4 default kept once, IPv6 default added")
check(!LockedTunnelRoutes.isPlaceholder(olmIPv4), "olm's address is no placeholder")

// The server's addresses stay outside the forced routes, bounded.
let server = LockedTunnelRoutes.ServerAddresses(
    ipv4: ["198.51.100.1", "198.51.100.1", "198.51.100.2", "198.51.100.3", "198.51.100.4", "198.51.100.5"],
    ipv6: ["2001:db8::1"])
check(server.ipv4 == ["198.51.100.1", "198.51.100.2", "198.51.100.3", "198.51.100.4"], "server addresses: deduplicated and bounded")
let blockingWithServer = LockedTunnelRoutes.blockingSettings(excluding: server)
check(LockedTunnelRoutes.routesEverything(blockingWithServer), "with the server excluded: still routes everything")
check(
    blockingWithServer.ipv4Settings?.excludedRoutes?.map(\.destinationAddress) == server.ipv4
        && blockingWithServer.ipv4Settings?.excludedRoutes?.allSatisfy({ $0.destinationSubnetMask == "255.255.255.255" }) == true,
    "server IPv4 addresses excluded as host routes")
check(
    blockingWithServer.ipv6Settings?.excludedRoutes?.map(\.destinationAddress) == ["2001:db8::1"]
        && blockingWithServer.ipv6Settings?.excludedRoutes?.first?.destinationNetworkPrefixLength == 128,
    "server IPv6 address excluded as a host route")
let olmWithServer = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
let olmWithServerIPv4 = NEIPv4Settings(addresses: ["100.90.128.5"], subnetMasks: ["255.255.255.255"])
olmWithServerIPv4.excludedRoutes = [NEIPv4Route(destinationAddress: "198.51.100.1", subnetMask: "255.255.255.255")]
olmWithServer.ipv4Settings = olmWithServerIPv4
LockedTunnelRoutes.enforce(on: olmWithServer, excluding: server)
LockedTunnelRoutes.enforce(on: olmWithServer, excluding: server)
check(
    olmWithServer.ipv4Settings?.excludedRoutes?.count == server.ipv4.count,
    "olm's own exclusion of the server isn't doubled, nor are ours on a second enforce")
check(
    LockedTunnelRoutes.blockingSettings().ipv4Settings?.excludedRoutes?.isEmpty ?? true,
    "no server addresses known: nothing excluded")

// MARK: - The extension: decoding the server and olm

func data(_ json: String) -> Data { Data(json.utf8) }

/// The settings answer decoded, or nil when decoding threw.
func decodedSettings(_ statusCode: Int, _ json: String) -> ExitNodeLockAPI.SettingsAnswer? {
    try? ExitNodeLockAPI.decodeSettings(statusCode: statusCode, data: data(json))
}

check(
    decodedSettings(
        200,
        #"{"data":{"settings":{"exitNodeLocked":true,"exitNodeSiteResourceId":10,"exitNodeLockUnavailable":true,"exitNodeLockUnavailableReason":"disabled","mtu":1280}},"success":true,"error":false,"message":"ok","status":200}"#)
        == .answered(
            ExitNodeLockAPI.Settings(
                exitNodeLocked: true, exitNodeSiteResourceId: 10, exitNodeLockUnavailable: true,
                exitNodeLockUnavailableReason: "disabled")),
    "extension decodes the lock fields")
check(
    decodedSettings(200, #"{"data":{"settings":null},"success":true}"#) == .answered(nil),
    "no managed settings decode as none")
let routeNotFound =
    #"{"data":null,"success":false,"error":true,"message":"The requests url is not found - /api/v1/org/my-org/my-client-settings","status":404,"stack":null}"#
check(decodedSettings(404, routeNotFound) == .noSettingsRoute, "the server's route-not-found 404")
check(decodedSettings(404, "not found") == nil, "a proxy's plain 404 throws")
check(
    decodedSettings(
        404, #"{"data":null,"success":false,"error":true,"message":"Organization not found","status":404}"#)
        == nil,
    "another JSON 404 throws")
check(!ExitNodeLockAPI.isRouteNotFound(statusCode: 502, data: data(routeNotFound)), "route-not-found only with 404")
check(
    ExitNodeLockAPI.isRouteNotFoundMessage("The requests url is not found - /api/v1/x")
        && !ExitNodeLockAPI.isRouteNotFoundMessage(nil),
    "route-not-found message, as APIClient reads it")
do {
    _ = try ExitNodeLockAPI.decodeSettings(statusCode: 401, data: data("{}"))
    check(false, "401 throws")
} catch {
    check(error as? ExitNodeLockAPI.Failure == .http(401), "401 throws")
}
do {
    _ = try ExitNodeLockAPI.decodeSettings(
        statusCode: 200, data: data(#"{"data":null,"success":false,"message":"nope"}"#))
    check(false, "a failed envelope throws")
} catch {
    check(error as? ExitNodeLockAPI.Failure == .rejected("nope"), "a failed envelope throws")
}
let page = try? ExitNodeLockAPI.decodeGatewayPage(
    statusCode: 200,
    data: data(#"{"data":{"siteResources":[{"siteResourceId":10,"niceId":"a","name":"A","mode":"gateway","enabled":true,"siteIds":[1,2]},{"siteResourceId":11,"niceId":"b","name":"B","mode":"gateway","enabled":false,"siteIds":[3]},{"siteResourceId":12,"niceId":"c","name":"C","mode":"host","enabled":true,"siteIds":[4]},{"siteResourceId":13,"niceId":"d","name":"D","mode":"gateway","enabled":true,"siteIds":[]}]},"success":true}"#))
check(page?.gateways.map(\.siteResourceId) == [10], "gateway list keeps usable exit nodes only")
check(page?.isLast == true, "a short page is the last")
check(
    ExitNodeLockAPI.baseURL("server.example")?.absoluteString == "https://server.example"
        && ExitNodeLockAPI.baseURL("https://server.example/")?.absoluteString == "https://server.example",
    "base URL normalized as APIClient does")
check(
    ExitNodeLockAPI.settingsURL(base: URL(string: "https://server.example")!, orgId: "my-org")?
        .absoluteString == "https://server.example/api/v1/org/my-org/my-client-settings",
    "settings URL")

// Redirects of requests that carry the session cookie.
let api = URL(string: "https://server.example/api/v1/org/o/my-client-settings")!
check(ExitNodeLockAPI.allowsRedirect(from: api, to: URL(string: "https://server.example/api/v1/other")!), "redirect: same host")
check(ExitNodeLockAPI.allowsRedirect(from: api, to: URL(string: "https://SERVER.example/x")!), "redirect: host case ignored")
check(!ExitNodeLockAPI.allowsRedirect(from: api, to: URL(string: "https://elsewhere.example/x")!), "redirect: other host refused")
check(!ExitNodeLockAPI.allowsRedirect(from: api, to: URL(string: "http://server.example/x")!), "redirect: to HTTP refused")
check(!ExitNodeLockAPI.allowsRedirect(from: api, to: URL(string: "https://server.example:8443/x")!), "redirect: other port refused")
check(
    ExitNodeLockAPI.allowsRedirect(
        from: URL(string: "http://server.example/x")!, to: URL(string: "https://server.example/x")!),
    "redirect: upgrade to HTTPS on the same host")
check(
    !ExitNodeLockAPI.allowsRedirect(
        from: URL(string: "http://server.example/x")!, to: URL(string: "http://server.example/y")!),
    "redirect: HTTP to HTTP refused")

let olmStatus = OlmLockStatus.decode(
    #"{"connected":true,"registered":true,"terminated":false,"orgId":"org1","peers":{"1":{"siteId":1},"7":{"siteId":7}},"gatewayActive":true,"gatewaySiteIds":[1],"gatewaySiteResourceId":10,"networkSettings":{}}"#)
check(
    olmStatus == OlmLockStatus(
        connected: true, registered: true, gatewayActive: true, gatewaySiteResourceId: 10,
        orgId: "org1", peerSiteIds: [1, 7]),
    "olm status decodes")
check(OlmLockStatus.decode("{}")?.live == false, "olm without a tunnel is not live")
check(
    OlmLockStatus.decode(#"{"connected":true,"registered":true,"peers":{"3":null}}"#)?.peerSiteIds == [3],
    "a null peer entry still decodes")

// MARK: - The extension: enforcement (ExitNodeLockEnforcer)

let lockedNode = ExitNodeLockAPI.Gateway(siteResourceId: 10, mode: "gateway", enabled: true, siteIds: [1, 2])
func status(gateway: Int? = nil, peers: Set<Int> = [1, 2], live: Bool = true) -> OlmLockStatus {
    OlmLockStatus(
        connected: live, registered: live, gatewayActive: gateway != nil,
        gatewaySiteResourceId: gateway, orgId: "org1", peerSiteIds: peers)
}
func lockSettings(_ id: Int?, unavailable: Bool? = nil, reason: String? = nil) -> ExitNodeLockAPI.Settings {
    ExitNodeLockAPI.Settings(
        exitNodeLocked: true, exitNodeSiteResourceId: id, exitNodeLockUnavailable: unavailable,
        exitNodeLockUnavailableReason: reason)
}

// Unlocked: nothing changes.
var unlockedEnforcer = ExitNodeLockEnforcer(locked: false, siteResourceId: 20, siteIds: [3])
check(!unlockedEnforcer.blocksOutsideTunnel, "unlocked: no blocking")
check(unlockedEnforcer.observe(now: 0, status: status()).isEmpty, "unlocked: olm not watched")
check(unlockedEnforcer.observe(now: 100, status: status()).isEmpty, "unlocked: still nothing later")
check(
    unlockedEnforcer.applySettings(ExitNodeLockAPI.Settings(exitNodeLocked: false, exitNodeSiteResourceId: 20)).isEmpty,
    "unlocked settings change nothing")
check(unlockedEnforcer.applySettings(nil).isEmpty, "no settings change nothing")

// Locked from the start: blocks before olm is up, quiet while the node is in use.
var enforcer = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2], gracePeriod: 10)
check(enforcer.blocksOutsideTunnel, "locked: blocking from the start")
check(enforcer.target == ExitNodeLockTarget(siteResourceId: 10, siteIds: [1, 2]), "locked: target from the options")
check(enforcer.observe(now: 0, status: status(live: false)).isEmpty, "not live: nothing to do")
check(enforcer.observe(now: 1, status: status(gateway: 10)).isEmpty, "node in use: nothing to do")
check(enforcer.applySettings(lockSettings(10)).isEmpty, "same lock from the server: nothing to do")
check(enforcer.nextRefreshInterval == ExitNodeLockEnforcer.refreshInterval, "all well: slow refresh")

// Gateway dropped: grace, then reselect with the sites olm has peers for, and ask the server.
check(enforcer.observe(now: 2, status: status(peers: [2])).isEmpty, "gateway gone: grace starts")
check(enforcer.observe(now: 11, status: status(peers: [2])).isEmpty, "still in grace")
check(
    enforcer.observe(now: 12, status: status(peers: [2])) == [.select(siteResourceId: 10, siteIds: [2]), .refresh],
    "after the grace: reselect with connected sites and refresh")
check(enforcer.selectFinished(succeeded: true).isEmpty, "select succeeded")
check(enforcer.observe(now: 13, status: status(gateway: 10)).isEmpty, "back in use")
check(enforcer.problem == nil, "no problem while in use")

// Selecting keeps failing: blocked, the user is told once.
var failing = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2], gracePeriod: 10)
var notified: [ExitNodeLockProblem] = []
var clock: TimeInterval = 0
for _ in 0..<ExitNodeLockEnforcer.selectFailuresBeforeNotInUse {
    _ = failing.observe(now: clock, status: status())
    clock += 10
    for action in failing.observe(now: clock, status: status()) {
        if case .select = action {
            for result in failing.selectFinished(succeeded: false) {
                if case .notify(let problem) = result { notified.append(problem) }
            }
        }
    }
    clock += 1
}
check(notified == [.notInUse], "repeated failed selects: blocked as notInUse, notified once")
check(failing.blocksOutsideTunnel, "still blocking after failed selects")
check(failing.nextRefreshInterval == ExitNodeLockEnforcer.retryInterval, "blocked: quick refresh")
check(failing.observe(now: clock, status: status(gateway: 10)) == [.clearNotice] && failing.problem == nil, "recovers when in use, notice withdrawn")

// None of the node's sites are peers: counts as a failed select, no select is tried.
var noPeers = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2], gracePeriod: 10)
_ = noPeers.observe(now: 0, status: status(peers: [5]))
check(noPeers.observe(now: 10, status: status(peers: [5])) == [.refresh], "no connected site: refresh only")

// The server reports the node unavailable: blocked with its reason, no reselecting.
var unavailable = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2], gracePeriod: 10)
check(
    unavailable.applySettings(lockSettings(10, unavailable: true, reason: "disabled"))
        == [.notify(.unavailable(reason: "disabled"))],
    "unavailable: notify with the reason")
check(unavailable.blocksOutsideTunnel, "unavailable: still blocking (stays up, no on-demand loop)")
_ = unavailable.observe(now: 0, status: status())
check(unavailable.observe(now: 20, status: status()).isEmpty, "unavailable: no reselecting")
check(
    unavailable.applySettings(lockSettings(10, unavailable: true, reason: "disabled")).isEmpty,
    "same reason again: not notified twice")
check(unavailable.applySettings(lockSettings(10)) == [.clearNotice], "available again, notice withdrawn")
check(
    unavailable.observe(now: 21, status: status()) == [.select(siteResourceId: 10, siteIds: [1, 2]), .refresh],
    "available again: reselect at once")
check(
    ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1])
        .blocksOutsideTunnel,
    "locked with a node blocks")
var lockWithoutNode = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1])
check(
    lockWithoutNode.applySettings(lockSettings(nil)) == [.notify(.unavailable(reason: nil))],
    "a lock without a node: blocked")

// The lock is lifted: blocking stops.
var lifted = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2])
check(lifted.applySettings(ExitNodeLockAPI.Settings(exitNodeLocked: false)) == [.applyRoutes], "lifted: routes change")
check(!lifted.blocksOutsideTunnel && lifted.target == nil, "lifted: no blocking, no target")
check(lifted.observe(now: 100, status: status()).isEmpty, "lifted: olm no longer watched")
var managesNone = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2])
check(managesNone.applySettings(nil) == [.applyRoutes], "a 2xx without settings: lifted")

// A known lock: only a 2xx that says unlocked lifts it (a 404 used to).
var keptBy404 = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2])
check(keptBy404.applyNoSettingsRoute().isEmpty && keptBy404.blocksOutsideTunnel, "known lock: a 404 keeps it")
check(keptBy404.settingsFetchFailed().isEmpty && keptBy404.blocksOutsideTunnel, "known lock: a failed fetch keeps it")
check(keptBy404.target != nil && keptBy404.problem == nil, "known lock: the node stays the target")
check(keptBy404.applySettings(ExitNodeLockAPI.Settings(exitNodeLocked: false)) == [.applyRoutes], "known lock: 2xx unlocked lifts it")

// Known unlocked: a failure or 404 keeps it unlocked.
var keptUnlocked = ExitNodeLockEnforcer(locked: false, siteResourceId: nil, siteIds: [])
check(keptUnlocked.settingsFetchFailed().isEmpty && !keptUnlocked.blocksOutsideTunnel, "known unlocked: a failed fetch keeps it")
check(keptUnlocked.applyNoSettingsRoute().isEmpty && !keptUnlocked.blocksOutsideTunnel, "known unlocked: a 404 keeps it")

// Nothing known (no lock state in the start options): blocked until a fetch answers.
var unknown = ExitNodeLockEnforcer(locked: nil, siteResourceId: nil, siteIds: [])
check(unknown.blocksOutsideTunnel && !unknown.lockKnown, "unknown: blocking from the start")
check(unknown.nextRefreshInterval == ExitNodeLockEnforcer.retryInterval, "unknown: quick refresh")
check(unknown.settingsFetchFailed() == [.notify(.settingsUnknown)], "unknown: a failed fetch tells the user")
check(unknown.settingsFetchFailed().isEmpty, "unknown: told once")
check(unknown.applyNoSettingsRoute() == [.applyRoutes, .clearNotice], "unknown: route-not-found 404 unlocks")
check(!unknown.blocksOutsideTunnel && unknown.lockKnown, "unknown: now known unlocked")
var unknownLocked = ExitNodeLockEnforcer(locked: nil, siteResourceId: nil, siteIds: [])
check(unknownLocked.applySettings(lockSettings(10)) == [.lookUp(siteResourceId: 10)], "unknown: a lock is looked up")
check(unknownLocked.applyNoSettingsRoute().isEmpty && unknownLocked.blocksOutsideTunnel, "unknown, then locked: a 404 no longer lifts it")

// Locked without the node's sites (the app couldn't look it up): blocked, looked up first.
var noSites = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [])
check(noSites.blocksOutsideTunnel && noSites.target == nil && noSites.problem == nil, "locked without sites: blocking, no target")
check(noSites.applySettings(lockSettings(10)) == [.lookUp(siteResourceId: 10)], "locked without sites: looked up")
check(noSites.applyLookup(siteResourceId: 10, gateways: [lockedNode]).isEmpty && noSites.target != nil, "locked without sites: found")

// What the extension reports to the app.
let reported = ExitNodeLockState(
    blocksOutsideTunnel: true, lockKnown: true, siteResourceId: nil,
    problem: .unavailable(reason: "disabled"))
check(
    (try? JSONDecoder().decode(ExitNodeLockState.self, from: JSONEncoder().encode(reported))) == reported,
    "state survives the provider message")
check(unavailable.state.problem == nil && unavailable.state.blocksOutsideTunnel, "state from the enforcer")

// A lock added while the tunnel runs unlocked: block, look the node up, then select it.
var added = ExitNodeLockEnforcer(locked: false, siteResourceId: nil, siteIds: [])
check(
    added.applySettings(lockSettings(10)) == [.applyRoutes, .lookUp(siteResourceId: 10)],
    "lock added: block and look the node up")
check(added.blocksOutsideTunnel && added.target == nil, "lock added: blocking before the node is known")
check(added.observe(now: 0, status: status()).isEmpty, "node unknown: nothing to select")
check(added.applyLookup(siteResourceId: 10, gateways: [lockedNode]).isEmpty, "lookup found the node")
check(
    added.observe(now: 1, status: status()) == [.select(siteResourceId: 10, siteIds: [1, 2]), .refresh],
    "new node: selected without waiting out the grace")

// The lock moves to another node: look it up; not listed or no list: blocked.
var moved = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2])
check(moved.applySettings(lockSettings(30)) == [.lookUp(siteResourceId: 30)], "lock moved: look up")
check(moved.target == nil, "lock moved: the old node is no longer the target")
check(moved.applyLookup(siteResourceId: 30, gateways: [lockedNode]) == [.notify(.notListed)], "moved node not listed: blocked")
check(moved.applySettings(lockSettings(30)) == [.lookUp(siteResourceId: 30)], "looked up again on the next refresh")
check(moved.applyLookup(siteResourceId: 30, gateways: nil) == [.notify(.lookupFailed)], "no list: blocked")
check(moved.applyLookup(siteResourceId: 30, gateways: nil).isEmpty, "a lookup nobody asked for is ignored")

// olm switched orgs: forget the old org's node, keep blocking until the new org's settings say.
var switched = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2])
check(switched.orgChanged() == [.refreshNow], "org changed: fetch now")
check(switched.blocksOutsideTunnel && switched.target == nil, "org changed: blocking, no old node")
check(!switched.lockKnown, "org changed: the new org's lock is unknown")
check(switched.applySettings(nil) == [.applyRoutes], "new org unlocked: lifted")
var switchedFromUnlocked = ExitNodeLockEnforcer(locked: false, siteResourceId: nil, siteIds: [])
check(switchedFromUnlocked.orgChanged() == [.refreshNow], "unlocked org changed: fetch now")
check(
    switchedFromUnlocked.settingsFetchFailed() == [.applyRoutes, .notify(.settingsUnknown)],
    "new org's fetch failed: blocked")
var switchedToLocked = ExitNodeLockEnforcer(locked: false, siteResourceId: nil, siteIds: [])
_ = switchedToLocked.orgChanged()
check(
    switchedToLocked.applySettings(lockSettings(10)) == [.applyRoutes, .lookUp(siteResourceId: 10)],
    "new org locked: blocked at once")

// The refresh spacing: an org change fetches at once, even right after a fetch.
var spacing = ExitNodeLockRefreshSpacing()
check(spacing.delay(for: .refresh, now: 0) == 0, "spacing: first refresh at once")
spacing.fetchStarted(now: 100)
check(spacing.delay(for: .refresh, now: 110) == nil, "spacing: a status poll's refresh waits")
check(spacing.delay(for: .refreshNow, now: 105) == 0, "spacing: an org change fetches at once")
check(spacing.delay(for: .refresh, now: 100 + ExitNodeLockRefreshSpacing.minimum) == 0, "spacing: refresh after the spacing")
check(spacing.delay(for: .applyRoutes, now: 200) == nil, "spacing: other actions fetch nothing")
var justFetched = ExitNodeLockEnforcer(locked: true, siteResourceId: 10, siteIds: [1, 2])
let orgActions = justFetched.orgChanged()
check(
    orgActions.compactMap { spacing.delay(for: $0, now: 101) } == [0],
    "an org switch right after a fetch still fetches at once")

// Messages for the extension's blocking state.
for problem in [ExitNodeLockProblem.unavailable(reason: "disabled"), .unavailable(reason: nil), .notListed, .lookupFailed, .notInUse, .settingsUnknown] {
    check(problem.blockingMessage.contains("blocks internet traffic"), "blocking message for \(problem)")
    check(problem.blockingStatus.contains("Disconnect"), "app status for \(problem) offers Disconnect")
}
check(!ExitNodeLockProblem.notInUse.isServerReported && ExitNodeLockProblem.notListed.isServerReported, "server-reported problems")

print(failures == 0 ? "All exit node lock tests passed" : "\(failures) exit node lock test(s) failed")
exit(failures == 0 ? 0 : 1)
