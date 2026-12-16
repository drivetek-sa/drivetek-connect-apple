import Foundation
import NetworkExtension

/// The network settings the tunnel applies while the org locks its exit node
/// (`ExitNodeLockEnforcer.blocksOutsideTunnel`): every IPv4 and IPv6 route goes into the
/// tunnel, whatever olm's gateway state is.
///
/// olm puts the IPv4 default route in its network settings only while a gateway is active,
/// drops it when the server clears the gateway, and never sets up IPv6. Routing everything into
/// the tunnel regardless means that while no site owns the gateway's AllowedIP (`0.0.0.0/0` in
/// olm's peer manager), WireGuard finds no peer for the packets and drops them: traffic is
/// blocked rather than sent outside the tunnel. No exit node carries IPv6 (olm's gateway claims
/// IPv4 only), so IPv6 is always dropped while locked.
///
/// The extension's own connections (WireGuard, hole punching, the control websocket, olm's DNS
/// lookups, the settings fetches) don't follow these routes: Network Extension keeps a
/// provider's own sockets out of its tunnel on iOS and macOS (olm relies on this too, see its
/// `physical_bind_other.go`).
///
/// Pure (no I/O); scripts/test-exit-node-lock.sh tests it.
nonisolated enum LockedTunnelRoutes {
    /// The IPv4 address used before olm has given one (start-up, after olm stops): the IPv4
    /// dummy address (RFC 7600), which nothing routes to.
    static let placeholderIPv4Address = "192.0.0.8"
    static let placeholderIPv4Mask = "255.255.255.255"
    /// The IPv6 address used to carry the IPv6 default route, from a unique local prefix.
    static let placeholderIPv6Address = "fd64:7444:6b00::1"
    static let placeholderIPv6PrefixLength = 128

    /// Settings that carry nothing but the default routes: used while locked and olm has no
    /// settings (before it registers, after it stops or clears them). No DNS servers: lookups
    /// to the system's resolvers follow the default routes into the tunnel too.
    static func blockingSettings() -> NEPacketTunnelNetworkSettings {
        enforce(on: NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1"))
    }

    /// Adds the IPv4 and IPv6 default routes to `settings` (olm's, converted), with placeholder
    /// addresses where olm gives none. Existing routes, excluded routes and DNS are kept.
    @discardableResult
    static func enforce(on settings: NEPacketTunnelNetworkSettings) -> NEPacketTunnelNetworkSettings {
        let ipv4 =
            settings.ipv4Settings
            ?? NEIPv4Settings(addresses: [placeholderIPv4Address], subnetMasks: [placeholderIPv4Mask])
        let ipv4Routes = ipv4.includedRoutes ?? []
        if !ipv4Routes.contains(where: isDefault) {
            ipv4.includedRoutes = ipv4Routes + [NEIPv4Route.default()]
        }
        settings.ipv4Settings = ipv4

        let ipv6 =
            settings.ipv6Settings
            ?? NEIPv6Settings(
                addresses: [placeholderIPv6Address],
                networkPrefixLengths: [NSNumber(value: placeholderIPv6PrefixLength)])
        let ipv6Routes = ipv6.includedRoutes ?? []
        if !ipv6Routes.contains(where: isDefault) {
            ipv6.includedRoutes = ipv6Routes + [NEIPv6Route.default()]
        }
        settings.ipv6Settings = ipv6
        return settings
    }

    /// Whether `settings` route everything into the tunnel.
    static func routesEverything(_ settings: NEPacketTunnelNetworkSettings) -> Bool {
        (settings.ipv4Settings?.includedRoutes ?? []).contains(where: isDefault)
            && (settings.ipv6Settings?.includedRoutes ?? []).contains(where: isDefault)
    }

    /// Whether these are the placeholder settings `enforce` added, which must not outlive the
    /// lock: olm's own settings never carry them.
    static func isPlaceholder(_ ipv4: NEIPv4Settings) -> Bool {
        ipv4.addresses == [placeholderIPv4Address]
    }

    static func isPlaceholder(_ ipv6: NEIPv6Settings) -> Bool {
        ipv6.addresses == [placeholderIPv6Address]
    }

    static func isDefault(_ route: NEIPv4Route) -> Bool {
        route.destinationAddress == "0.0.0.0" && route.destinationSubnetMask == "0.0.0.0"
    }

    static func isDefault(_ route: NEIPv6Route) -> Bool {
        route.destinationNetworkPrefixLength.intValue == 0
            && (route.destinationAddress == "::" || route.destinationAddress == "0:0:0:0:0:0:0:0")
    }
}
