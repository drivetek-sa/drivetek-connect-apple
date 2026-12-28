import NetworkExtension
import os.log
import DrivetekConnectGo

class PacketTunnelProvider: NEPacketTunnelProvider {
    private var tunnelAdapter: TunnelAdapter?
    private let logger: DrivetekConnectLog = {
        let subsystem = Bundle.main.bundleIdentifier ?? "sa.drivetek.connect.PacketTunnel"
        let log = DrivetekConnectLog(subsystem: subsystem, category: "PacketTunnelProvider")
        // Log the subsystem being used for debugging
        os_log("PacketTunnelProvider initialized with subsystem: %{public}@", log: log, type: .debug, subsystem)
        return log
    }()
    
    override init() {
        super.init()
    }
    
    private static let tunnelStartConfigJSONKey = "tunnelStartConfigJSON"

    override func startTunnel(options: [String : NSObject]?, completionHandler: @escaping (Error?) -> Void) {
        os_log("startTunnel called with options: %{public}@", log: logger, type: .debug, options?.description ?? "nil")

        guard let resolvedOptions = resolveStartOptions(options) else {
            let error = NSError(domain: "PacketTunnelProvider", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "Tunnel options are required but were not provided"
            ])
            os_log(
                "Tunnel start failed: could not resolve app options or tunnelStartConfigJSON",
                log: logger, type: .error)
            completionHandler(error)
            return
        }

        // Initialize the tunnel adapter
        tunnelAdapter = TunnelAdapter(with: self)

        // Use the tunnel adapter to start the tunnel and discover the file descriptor
            tunnelAdapter?.start(options: resolvedOptions) { [weak self] (error: Error?) in
            if let error = error {
                os_log("Tunnel start failed: %{public}@", log: self?.logger ?? .default, type: .error, error.localizedDescription)
                #if os(iOS)
                VPNWidgetStatusStore.publishFromTunnelExtension(
                    isConnected: false,
                    isBusy: false
                )
                #endif
            } else {
                os_log("Tunnel start completed successfully", log: self?.logger ?? .default, type: .info)
                #if os(iOS)
                let endpoint = Self.stringValue(resolvedOptions, "endpoint")
                VPNWidgetStatusStore.publishFromTunnelExtension(
                    isConnected: true,
                    isBusy: false,
                    serverHostname: endpoint
                )
                #endif
            }
            completionHandler(error)
        }
    }

    /// Resolves tunnel start options from either:
    /// - App `startVPNTunnel` flat options (`endpoint`, `id`, …), or
    /// - JSON blob in options (`tunnelStartConfigJSON`), iOS `VendorData`, or
    ///   `protocolConfiguration.providerConfiguration`.
    ///
    /// iOS on-demand does **not** pass nil options — it passes a system dict with
    /// `is-on-demand` and wraps providerConfiguration under `VendorData`.
    private func resolveStartOptions(_ options: [String: NSObject]?) -> [String: NSObject]? {
        let jsonString =
            Self.extractTunnelStartConfigJSON(from: options)
            ?? Self.extractTunnelStartConfigJSON(
                fromProviderConfiguration:
                    (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration)
        let decodedFromJSON = jsonString.flatMap { Self.decodeTunnelStartConfigJSON($0) }

        let hasFlatAppOptions =
            options.map {
                Self.stringValue($0, "endpoint") != nil && Self.stringValue($0, "id") != nil
                    && Self.stringValue($0, "secret") != nil
            } ?? false

        // Prefer flat app options when present (explicit startVPNTunnel).
        if let options, hasFlatAppOptions {
            os_log(
                "Tunnel start: app-initiated (flat options, %{public}d keys)",
                log: logger, type: .info, options.count)
            // An MDM's configuration can't hold the start config, so keep it for the
            // profile's on-demand starts (`StoredStartConfig`).
            if !configurationHoldsStartConfig, let json = jsonString {
                StoredStartConfig.save(json, log: logger)
            }
            return options
        }

        // On-demand / Always On / fallback: decoded JSON blob.
        if let decodedFromJSON {
            let onDemand = options?["is-on-demand"] != nil
            os_log(
                "Tunnel start: %{public}@ (decoded tunnelStartConfigJSON, %{public}d keys)",
                log: logger, type: .info,
                onDemand ? "on-demand / Always On" : "JSON fallback",
                decodedFromJSON.count)
            return decodedFromJSON
        }

        // A start the MDM's VPN profile made (its on-demand rules, or the user in Settings):
        // the start config the app last gave this tunnel.
        if !configurationHoldsStartConfig, let json = StoredStartConfig.load(log: logger),
            let stored = Self.decodeTunnelStartConfigJSON(json)
        {
            os_log(
                "Tunnel start: profile-initiated (kept start config, %{public}d keys)",
                log: logger, type: .info, stored.count)
            return stored
        }

        os_log(
            "Tunnel start: resolve failed (flat=%{public}d json=%{public}d optionKeys=%{public}@)",
            log: logger, type: .error,
            hasFlatAppOptions ? 1 : 0,
            decodedFromJSON != nil ? 1 : 0,
            options?.keys.sorted().joined(separator: ",") ?? "nil")
        return nil
    }

    /// Whether this VPN configuration carries the start config itself, as the ones the app
    /// creates do once it has connected (`TunnelManager.persistTunnelStartConfig`). An MDM's
    /// configuration doesn't: the app can't change it, so the tunnel keeps the start config.
    private var configurationHoldsStartConfig: Bool {
        Self.extractTunnelStartConfigJSON(
            fromProviderConfiguration:
                (protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration)
            != nil
    }

    private static func extractTunnelStartConfigJSON(from options: [String: NSObject]?)
        -> String?
    {
        guard let options else { return nil }
        if let json = stringValue(options, tunnelStartConfigJSONKey) {
            return json
        }
        // iOS on-demand wraps providerConfiguration as VendorData (NSDictionary).
        if let vendor = options["VendorData"] as? NSDictionary {
            if let json = vendor[tunnelStartConfigJSONKey] as? String {
                return json
            }
            if let json = vendor[tunnelStartConfigJSONKey] as? NSString {
                return json as String
            }
        }
        return nil
    }

    private static func extractTunnelStartConfigJSON(
        fromProviderConfiguration providerConfiguration: [String: Any]?
    ) -> String? {
        providerConfiguration?[tunnelStartConfigJSONKey] as? String
    }

    private static func decodeTunnelStartConfigJSON(_ json: String) -> [String: NSObject]? {
        guard let data = json.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        var converted: [String: NSObject] = [:]
        for (key, value) in object {
            if let object = value as? NSObject {
                converted[key] = object
            }
        }
        return converted.isEmpty ? nil : converted
    }

    private static func stringValue(_ options: [String: NSObject], _ key: String) -> String? {
        if let string = options[key] as? String { return string }
        if let string = options[key] as? NSString { return string as String }
        return nil
    }
    
    #if os(macOS)
    /// Seconds a stop may take before the extension exits anyway. Above the Go side's own stop
    /// timeout (`stopTunnelTimeout` in DrivetekConnectGo/main.go), which logs the goroutine
    /// stacks first.
    private static let stopWatchdogSeconds = 8
    #endif

    override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
        os_log("stopTunnel called with reason: %d", log: logger, type: .debug, reason.rawValue)

        #if os(macOS)
        // A stop that blocks would keep this process alive with the socket open and its last
        // status ("connected"), and every later Connect would fail. Exit anyway if it does.
        let logger = self.logger
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + .seconds(Self.stopWatchdogSeconds)
        ) {
            os_log(
                "Tunnel stop did not finish within %d seconds; exiting the extension",
                log: logger, type: .error, Self.stopWatchdogSeconds)
            LogFileWriter.shared.flush()
            exit(0)
        }
        #endif

        // Use the tunnel adapter to stop the Go tunnel
        if let error = tunnelAdapter?.stop() {
            os_log("Error stopping tunnel adapter: %{public}@", log: logger, type: .error, error.localizedDescription)
        } else {
            os_log("Tunnel stopped successfully", log: logger, type: .info)
        }

        #if os(iOS)
        VPNWidgetStatusStore.publishFromTunnelExtension(
            isConnected: false,
            isBusy: false
        )
        #endif
        
        completionHandler()
        
        #if os(macOS)
        // HACK: This is a workaround for Apple bug 32073323.
        // System extensions on macOS sometimes don't terminate properly without this.
        LogFileWriter.shared.flush()
        exit(0)
        #endif
    }
    
    /// Messages from the app: how the exit node lock stands (`ExitNodeLockMessage`), or a JSON
    /// object (`TunnelManager.ProviderMessage`). For an MDM's configuration the app sends the current start config (`startConfig`), or asks to forget
    /// it (`forgetStartConfig`) before logging out or switching accounts.
    override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
        // The app asks how the exit node lock stands (ExitNodeLockMessage), as the extension
        // enforces it: the app's own API calls may not get through while traffic is blocked.
        let refresh = messageData == ExitNodeLockMessage.refresh
        if refresh || messageData == ExitNodeLockMessage.state {
            guard let tunnelAdapter else {
                completionHandler?(nil)
                return
            }
            tunnelAdapter.exitNodeLockState(refresh: refresh) { state in
                completionHandler?(state.flatMap { try? JSONEncoder().encode($0) })
            }
            return
        }
        guard let message = try? JSONSerialization.jsonObject(with: messageData) as? [String: Any]
        else {
            completionHandler?(nil)
            return
        }
        if !configurationHoldsStartConfig {
            if let json = message["startConfig"] as? String {
                StoredStartConfig.save(json, log: logger)
            } else if message["forgetStartConfig"] as? Bool == true {
                StoredStartConfig.delete(log: logger)
            }
        }
        completionHandler?(nil)
    }
    
    override func sleep(completionHandler: @escaping () -> Void) {
        #if os(iOS)
            // Low power mode disconnects the control websocket and throttles
            // monitoring intervals, which matters on iOS: the extension keeps
            // running in the background under a tight execution/battery budget,
            // and idle pings/reconnect attempts would eat into it for no benefit
            // while the device is asleep or backgrounded.
            os_log("Device going to sleep, setting power mode to low", log: logger, type: .info)
            setPowerMode(mode: "low")
        #else
            // macOS: leave the control websocket connected through sleep rather
            // than tearing it down. Real system sleep halts all process timers,
            // so there's no idle-loop cost to avoid here the way there is on
            // iOS - and leaving it connected keeps its own dead-connection
            // detection (read-deadline/pong, see websocket.Client) armed, so
            // recovery on wake is driven by an actual failed round trip instead
            // of a fixed timer guessing the network is back. See wake() below.
            os_log("Device going to sleep (macOS, leaving control connection intact)", log: logger, type: .info)
        #endif
        completionHandler()
    }

    override func wake() {
        #if os(iOS)
            os_log("Device waking up, setting power mode to normal", log: logger, type: .info)
            setPowerMode(mode: "normal")
        #else
            // Nudge the (never-disconnected) control websocket with an immediate
            // ping rather than forcing a full reconnect: a live connection
            // confirms itself in one round trip, and a dead one starts
            // reconnecting right away via the same path a failed scheduled ping
            // would trigger. See pokeConnection/PokeConnection.
            os_log("Device waking up, poking control connection", log: logger, type: .info)
            pokeConnection()
        #endif
        sweepStaleDNS()
    }

    private func pokeConnection() {
        if let result = DrivetekConnectGo.pokeConnection() {
            let message = String(cString: result)
            result.deallocate()
            os_log("pokeConnection returned: %{public}@", log: logger, type: .debug, message)
        } else {
            os_log("Failed to call Go pokeConnection function (returned nil)", log: logger, type: .error)
        }
    }

    // Best-effort cleanup of any stale DNS override left behind by a previous
    // unclean shutdown (e.g. a crashed/killed extension process). wake() is a
    // reliable place to run this: it's invoked by the OS after every sleep.
    private func sweepStaleDNS() {
        if let result = DrivetekConnectGo.sweepStaleDNS() {
            let message = String(cString: result)
            result.deallocate()
            os_log("sweepStaleDNS returned: %{public}@", log: logger, type: .debug, message)
        } else {
            os_log("Failed to call Go sweepStaleDNS function (returned nil)", log: logger, type: .error)
        }
    }

    private func setPowerMode(mode: String) {
        let modeCString = mode.utf8CString
        let modePtr = UnsafeMutablePointer<CChar>.allocate(capacity: modeCString.count)
        modeCString.withUnsafeBufferPointer { buffer in
            modePtr.initialize(from: buffer.baseAddress!, count: buffer.count)
        }
        defer {
            modePtr.deallocate()
        }
        
        if let result = DrivetekConnectGo.setPowerMode(modePtr) {
            let message = String(cString: result)
            result.deallocate()
            os_log("setPowerMode returned: %{public}@", log: logger, type: .debug, message)
            
            if message.lowercased().contains("error") || message.lowercased().contains("fail") {
                os_log("Failed to set power mode: %{public}@", log: logger, type: .error, message)
            }
        } else {
            os_log("Failed to call Go setPowerMode function (returned nil)", log: logger, type: .error)
        }
    }
}


/// The start config the app last gave this tunnel, kept for an MDM's VPN configuration. The
/// app can't save one into that configuration, and starts its profile makes (on-demand rules,
/// the VPN switch in Settings) carry none, so without this they couldn't sign in.
///
/// One file in the extension's own container, readable only by it: iOS's extension sandbox,
/// with file protection until the first unlock so on-demand starts after a restart work; on
/// macOS the system extension's (root's) sandbox container. It holds the same credentials
/// the app writes into its own configurations.
enum StoredStartConfig {
    private static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("tunnel-start-config.json")
    }

    static func save(_ json: String, log: DrivetekConnectLog) {
        guard let url = fileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
                let options: Data.WritingOptions = [
                    .atomic, .completeFileProtectionUntilFirstUserAuthentication,
                ]
            #else
                let options: Data.WritingOptions = [.atomic]
            #endif
            try Data(json.utf8).write(to: url, options: options)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o600], ofItemAtPath: url.path)
            os_log("Kept the start config for profile starts", log: log, type: .info)
        } catch {
            os_log(
                "Keeping the start config failed: %{public}@", log: log, type: .error,
                error.localizedDescription)
        }
    }

    static func load(log: DrivetekConnectLog) -> String? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else {
            os_log("No kept start config", log: log, type: .info)
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func delete(log: DrivetekConnectLog) {
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
        os_log("Forgot the kept start config", log: log, type: .info)
    }
}
