import Foundation
import NetworkExtension

/// The network settings the tunnel applies while the org locks its exit node
/// (`ExitNodeLockEnforcer.blocksOutsideTunnel`): every IPv4 and IPv6 route goes into the
/// tunnel, whatever olm's gateway state is, except the server's own addresses.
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
/// `physical_bind_other.go`). The app's are not the provider's, so the server's addresses
/// (`ServerAddresses`, at most `ServerAddresses.limit` of each family) are excluded: the app's
/// API calls reach the server while traffic is blocked, as olm's own exclusions let them in
/// gateway mode. Nothing else is excluded.
///
/// Default routes don't cover the directly connected networks: the system keeps reaching the
/// local subnet, and a resolver on it, outside the tunnel (neither `includeAllNetworks` nor
/// `enforceRoutes` is set). Other resolvers are reached through the default routes, so their
/// lookups are dropped while blocked.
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

    /// The server's resolved addresses, excluded from the forced routes. Bounded: at most
    /// `limit` of each family, in the order resolved, without duplicates.
    struct ServerAddresses: Equatable {
        static let limit = 4

        private(set) var ipv4: [String] = []
        private(set) var ipv6: [String] = []

        init(ipv4: [String] = [], ipv6: [String] = []) {
            self.ipv4 = Self.bounded(ipv4)
            self.ipv6 = Self.bounded(ipv6)
        }

        var isEmpty: Bool { ipv4.isEmpty && ipv6.isEmpty }

        private static func bounded(_ addresses: [String]) -> [String] {
            var seen = Set<String>()
            return Array(addresses.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(limit))
        }
    }

    /// Settings that carry nothing but the default routes (less the server's addresses): used
    /// while locked and olm has no settings (before it registers, after it stops or clears
    /// them). No DNS servers.
    static func blockingSettings(excluding server: ServerAddresses = ServerAddresses())
        -> NEPacketTunnelNetworkSettings
    {
        enforce(on: NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1"), excluding: server)
    }

    /// Adds the IPv4 and IPv6 default routes to `settings` (olm's, converted), with placeholder
    /// addresses where olm gives none, and excludes the server's addresses. Existing routes,
    /// excluded routes and DNS are kept.
    @discardableResult
    static func enforce(
        on settings: NEPacketTunnelNetworkSettings,
        excluding server: ServerAddresses = ServerAddresses()
    ) -> NEPacketTunnelNetworkSettings {
        let ipv4 =
            settings.ipv4Settings
            ?? NEIPv4Settings(addresses: [placeholderIPv4Address], subnetMasks: [placeholderIPv4Mask])
        let ipv4Routes = ipv4.includedRoutes ?? []
        if !ipv4Routes.contains(where: isDefault) {
            ipv4.includedRoutes = ipv4Routes + [NEIPv4Route.default()]
        }
        var ipv4Excluded = ipv4.excludedRoutes ?? []
        for address in server.ipv4
        where !ipv4Excluded.contains(where: {
            $0.destinationAddress == address && $0.destinationSubnetMask == "255.255.255.255"
        }) {
            ipv4Excluded.append(NEIPv4Route(destinationAddress: address, subnetMask: "255.255.255.255"))
        }
        if !ipv4Excluded.isEmpty { ipv4.excludedRoutes = ipv4Excluded }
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
        var ipv6Excluded = ipv6.excludedRoutes ?? []
        for address in server.ipv6
        where !ipv6Excluded.contains(where: {
            $0.destinationAddress == address && $0.destinationNetworkPrefixLength.intValue == 128
        }) {
            ipv6Excluded.append(
                NEIPv6Route(destinationAddress: address, networkPrefixLength: NSNumber(value: 128)))
        }
        if !ipv6Excluded.isEmpty { ipv6.excludedRoutes = ipv6Excluded }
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
