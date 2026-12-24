import Foundation
import os.log

// Log messages go to the unified log (Console, `log stream`) and to a log file the app's Logs
// view reads. The app can't read the unified log back: `OSLogStore` only sees the current
// process, and most of what matters happens in the tunnel extension.
//
// Each process writes its own file so no file is shared between writers: the tunnel extension
// (Swift and Go) writes `tunnel.log`, the app writes `app.log`. Each file is rotated once it
// passes `LogFiles.maxFileSize`, keeping one backup (`tunnel.log.1`).

/// The severity written to the log file and shown in the Logs view.
nonisolated enum LogSeverity: String, Comparable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    /// Messages below this are only sent to the unified log, as on the desktop apps,
    /// whose default log level is info.
    static let minimumForFile: LogSeverity = .info

    init(_ type: OSLogType) {
        switch type {
        case .debug: self = .debug
        case .info, .default: self = .info
        case .error, .fault: self = .error
        default: self = .info
        }
    }

    /// Levels passed by Go through `goLogToOSLog`: 0=debug, 1=info, 2=warn, 3=error, 4=fault.
    init(goLevel: Int32) {
        switch goLevel {
        case 0: self = .debug
        case 1: self = .info
        case 2: self = .warn
        default: self = .error
        }
    }

    private var order: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }

    static func < (lhs: LogSeverity, rhs: LogSeverity) -> Bool {
        lhs.order < rhs.order
    }
}

/// Where the log files live.
nonisolated enum LogFiles {
    static let maxFileSize: UInt64 = 2 * 1024 * 1024

    /// Whether this process is the tunnel extension rather than the app.
    static let isTunnelProcess: Bool = {
        let ext = Bundle.main.bundleURL.pathExtension
        return ext == "appex" || ext == "systemextension"
    }()

    /// The file the tunnel extension writes.
    static var tunnelURL: URL? {
        #if os(macOS)
        // The system extension runs as root, so its app group container is root's. Write
        // somewhere the app (running as the user) can read instead.
        return URL(fileURLWithPath: "/Library/Logs/DrivetekConnect/tunnel.log")
        #else
        return appGroupLogsDirectory?.appendingPathComponent("tunnel.log")
        #endif
    }

    /// The file the app writes.
    static var appURL: URL? {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DrivetekConnect/app.log")
        #else
        return appGroupLogsDirectory?.appendingPathComponent("app.log")
        #endif
    }

    /// The files the Logs view shows, in no particular order.
    static var all: [URL] {
        [tunnelURL, appURL].compactMap { $0 }
    }

    static func backupURL(for url: URL) -> URL {
        url.appendingPathExtension("1")
    }

    #if os(macOS)
    /// Moves the log folder of the app's earlier name ("Pangolin", beside the current one) to
    /// the folder of url, once: the process that owns the folder does it, the app for its log
    /// in the user's Library and the tunnel, as root, for its log in /Library. Returns what it
    /// did, for the log, or nil when there was nothing to move.
    static func moveLegacyDirectory(for url: URL) -> String? {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        let legacy = directory.deletingLastPathComponent()
            .appendingPathComponent("Pangolin", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: legacy.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return nil }
        if !fm.fileExists(atPath: directory.path), (try? fm.moveItem(at: legacy, to: directory)) != nil {
            return "Moved the log folder \(legacy.path) to \(directory.path)"
        }
        // The new folder exists already: keep its files and bring over the others.
        try? fm.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        for name in (try? fm.contentsOfDirectory(atPath: legacy.path)) ?? [] {
            let target = directory.appendingPathComponent(name)
            if !fm.fileExists(atPath: target.path) {
                try? fm.moveItem(at: legacy.appendingPathComponent(name), to: target)
            }
        }
        try? fm.removeItem(at: legacy)
        return "Moved the logs in \(legacy.path) to \(directory.path)"
    }
    #endif

    #if os(iOS)
    private static var appGroupLogsDirectory: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: "group.sa.drivetek.connect")?
            .appendingPathComponent("Logs", isDirectory: true)
    }
    #endif
}

/// The line format of the log files: `2006-01-02 15:04:05.000 LEVEL message`. Further lines of a
/// multi-line message start with a tab.
nonisolated enum LogLineFormat {
    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    /// Length of a formatted timestamp.
    static let stampLength = 23

    static func stamp(_ date: Date) -> String {
        stampFormatter.string(from: date)
    }

    static func format(date: Date, severity: LogSeverity, message: String) -> String {
        let body = message
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\n\t")
        return "\(stamp(date)) \(severity.rawValue) \(body)\n"
    }
}

/// Appends lines to this process's log file, rotating it when it gets too large.
nonisolated final class LogFileWriter: @unchecked Sendable {
    static let shared = LogFileWriter(
        url: LogFiles.isTunnelProcess ? LogFiles.tunnelURL : LogFiles.appURL)

    private let url: URL?
    private let queue = DispatchQueue(label: "sa.drivetek.connect.LogFileWriter", qos: .utility)
    // Only used on `queue`.
    private var handle: FileHandle?
    private var size: UInt64 = 0
    #if os(macOS)
    private var movedLegacyDirectory = false
    #endif

    init(url: URL?) {
        self.url = url
    }

    /// Appends message unless it's below `LogSeverity.minimumForFile`; `evenBelowMinimum` writes
    /// it anyway, for the few debug messages worth keeping (`GoDebugLogFilter`).
    func write(_ severity: LogSeverity, _ message: String, evenBelowMinimum: Bool = false) {
        guard evenBelowMinimum || severity >= LogSeverity.minimumForFile, url != nil else { return }
        let line = LogLineFormat.format(date: Date(), severity: severity, message: message)
        queue.async { self.append(line) }
    }

    /// Waits until every line written so far is in the file. Call before `exit`, which would
    /// drop lines still queued.
    func flush() {
        queue.sync {}
    }

    private func append(_ line: String) {
        guard let url else { return }
        var data = Data(line.utf8)
        if handle == nil {
            #if os(macOS)
            if !movedLegacyDirectory {
                movedLegacyDirectory = true
                if let note = LogFiles.moveLegacyDirectory(for: url) {
                    os_log(
                        "%{public}@", log: OSLog(subsystem: "sa.drivetek.connect", category: "LogFileWriter"),
                        type: .info, note)
                    data = Data(LogLineFormat.format(date: Date(), severity: .info, message: note).utf8) + data
                }
            }
            #endif
            open(url)
        }
        if handle != nil, size + UInt64(data.count) > LogFiles.maxFileSize {
            rotate(url)
        }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
            size += UInt64(data.count)
        } catch {
            // Reopen on the next write, e.g. after the file was deleted.
            try? handle.close()
            self.handle = nil
        }
    }

    private func open(_ url: URL) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755])
            if !fm.fileExists(atPath: url.path) {
                // Readable by everyone: on macOS the tunnel runs as root and the app as the user.
                fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o644])
            }
            let handle = try FileHandle(forWritingTo: url)
            size = try handle.seekToEnd()
            self.handle = handle
        } catch {
            os_log(
                "Failed to open log file %{public}@: %{public}@",
                log: OSLog(subsystem: "sa.drivetek.connect", category: "LogFileWriter"),
                type: .error, url.path, error.localizedDescription)
        }
    }

    private func rotate(_ url: URL) {
        try? handle?.close()
        handle = nil
        let fm = FileManager.default
        let backup = LogFiles.backupURL(for: url)
        try? fm.removeItem(at: backup)
        try? fm.moveItem(at: url, to: backup)
        open(url)
    }
}

/// Picks the Go tunnel library's DNS debug messages that the log file keeps, so the Logs view
/// shows how a resource's name resolved: the records olm adds, and each lookup of a name under a
/// resource's domain (its type, then whether a record answered or it went upstream or to the
/// system's DNS). Lookups of other names stay out, which keeps everyday browsing out of the file
/// and the file from filling up. A few rare messages about the DNS servers themselves are kept
/// too. The message texts are olm v1.11.2's (`dns/dns_proxy.go`, `dns/sysresolver.go`).
nonisolated final class GoDebugLogFilter: @unchecked Sendable {
    static let shared = GoDebugLogFilter()

    private let lock = NSLock()
    /// Lowercased parent domains of the names olm has records for, e.g. `edge.aloqaili.xyz`.
    private var zones: Set<String> = []

    /// Whether the debug message is kept in the log file. Records the domains of added records.
    func keeps(_ message: String) -> Bool {
        if let name = Self.name(in: message, after: "Adding dns record for domain ") {
            // The parent of drop.edge.example.com, or of *.edge.example.com, is edge.example.com.
            // A name whose parent would be a top-level domain (example.com) is its own zone, so
            // lookups of every .com name aren't kept.
            let normalized = Self.normalize(name)
            let parent = normalized.firstIndex(of: ".").map { String(normalized[normalized.index(after: $0)...]) }
            lock.lock()
            zones.insert(parent.flatMap { $0.contains(".") ? $0 : nil } ?? normalized)
            lock.unlock()
            return true
        }
        if message.hasPrefix("Found local PTR record for ")
            || (message.hasPrefix("Found ") && message.contains(" local record(s) for "))
        {
            return true
        }
        for prefix in ["DNS query for ", "No local record for ", "Query for "] {
            if let name = Self.name(in: message, after: prefix) {
                return isUnderZone(Self.normalize(name))
            }
        }
        return Self.keptAlways.contains { message.hasPrefix($0) }
    }

    private static let keptAlways = [
        "Primary DNS failed, trying secondary",
        "System DNS candidates changed",
        "Discarding DNS server",
        "TCP retry of truncated answer",
    ]

    private func isUnderZone(_ name: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        var suffix = Substring(name)
        while true {
            if zones.contains(String(suffix)) { return true }
            guard let dot = suffix.firstIndex(of: ".") else { return false }
            suffix = suffix[suffix.index(after: dot)...]
        }
    }

    /// The word after prefix, without a trailing comma, when message starts with prefix.
    private static func name(in message: String, after prefix: String) -> String? {
        guard message.hasPrefix(prefix) else { return nil }
        let word = message.dropFirst(prefix.count).prefix { $0 != " " && $0 != "," }
        return word.isEmpty ? nil : String(word)
    }

    /// Lowercased, without the trailing dot of a fully qualified name.
    private static func normalize(_ name: String) -> String {
        var name = name.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }
}

/// A log category whose messages also go to the log file. Pass it as `log:` to `os_log` in place
/// of an `OSLog`; the `os_log` overload below handles it.
nonisolated final class DrivetekConnectLog: Sendable {
    let osLog: OSLog
    let category: String

    init(subsystem: String, category: String) {
        self.osLog = OSLog(subsystem: subsystem, category: category)
        self.category = category
    }

    static let `default` = DrivetekConnectLog(
        subsystem: Bundle.main.bundleIdentifier ?? "sa.drivetek.connect", category: "General")
}

/// Logs to the unified log, like the `os_log` it overloads, and to the log file.
///
/// The message is formatted here rather than by `os_log`, so arguments are always public in the
/// unified log. The file holds the same text, so don't log secrets either way.
nonisolated func os_log(
    _ message: StaticString, log: DrivetekConnectLog, type: OSLogType = .default, _ args: CVarArg...
) {
    let format = message.description
        .replacingOccurrences(of: "%{public}", with: "%")
        .replacingOccurrences(of: "%{private}", with: "%")
    let text = args.isEmpty ? format : String(format: format, arguments: args)
    os_log("%{public}@", log: log.osLog, type: type, text)
    LogFileWriter.shared.write(LogSeverity(type), "[\(log.category)] \(text)")
}
