// Tests for the exit node lock decisions in DrivetekConnect/Shared/Model/Models.swift
// (ExitNodeLockProblem, ExitNodePlan, LockedGatewayWatch). The project has no XCTest target, so
// scripts/test-exit-node-lock.sh compiles this file with Models.swift and runs it on a Mac.

import Foundation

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

print(failures == 0 ? "All exit node lock tests passed" : "\(failures) exit node lock test(s) failed")
exit(failures == 0 ? 0 : 1)
