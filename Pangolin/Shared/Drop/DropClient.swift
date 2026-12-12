import CryptoKit
import Foundation

// Drop: a Taildrop stand-in over Pangolin. Pangolin connects clients to sites, never to each
// other, so files wait on a small inbox server until the receiving device collects them: dufs
// with one folder per device, published as the org's private resource named `drop`. The
// protocol is pgdrop's (homelab repo, `pangolin/drop/`), so this app, the desktop app, the
// `pgdrop` command and the phone shortcuts all interoperate:
//
// - send: PUT to a hidden `.name.part` in the receiver's folder, then MOVE it to a free name
//   (a clash becomes `name (2).ext`), so a receiver never sees half a file;
// - receive: list your folder (`?json`), take files the server's upload list
//   (`/.status/busy`) shows complete, download, check the SHA-256 (`?hash`), then DELETE.

/// One entry of a dufs `?json` listing.
nonisolated struct DropEntry: Decodable, Hashable, Sendable {
    let path_type: String
    let name: String
    /// Milliseconds since 1970.
    let mtime: Int64
    let size: Int64?

    var isFile: Bool { path_type == "File" || path_type == "SymlinkFile" }
    var isDir: Bool { path_type == "Dir" || path_type == "SymlinkDir" }
}

private nonisolated struct DropListing: Decodable, Sendable {
    let paths: [DropEntry]
}

/// The uploads the server is still writing, as "inbox/name", at server time `time` (ms).
/// drop-busy rewrites it every second.
nonisolated struct DropBusyList: Sendable, Equatable {
    let time: Int64
    let open: Set<String>

    static func parse(_ text: String) -> DropBusyList? {
        let lines = text.split(separator: "\n").map(String.init)
        guard let first = lines.first, let time = Int64(first.trimmingCharacters(in: .whitespaces))
        else { return nil }
        return DropBusyList(time: time, open: Set(lines.dropFirst()))
    }
}

nonisolated enum DropError: LocalizedError, Sendable {
    case http(Int, String)
    case hashMismatch(String)
    case badName(String)

    var errorDescription: String? {
        switch self {
        case let .http(code, what): return "\(what): HTTP \(code)"
        case let .hashMismatch(name): return "\(name): checksum mismatch, left on the server"
        case let .badName(name): return "Not a usable file name: \(name)"
        }
    }

    var isNotFound: Bool {
        if case .http(404, _) = self { return true }
        return false
    }
}

/// Pure rules shared by the receiver and the UI.
nonisolated enum DropRules {
    /// The server's resource name that turns Drop on for an org.
    static let resourceName = "drop"
    /// Without a fresh upload list, a file must be untouched this long before it's collected.
    static let settle: TimeInterval = 30
    /// An upload list older than this (by the server's clock) isn't trusted.
    static let busyStale: TimeInterval = 30

    /// Whether a file has finished uploading. With a fresh upload list: it isn't open on the
    /// server and was last written before the list was made. Without one: it hasn't changed
    /// for `settle` seconds. The rule pgdrop and the desktop app use.
    static func isReady(_ entry: DropEntry, inbox: String, busy: DropBusyList?, now: Date) -> Bool {
        let nowMs = now.timeIntervalSince1970 * 1000
        if let busy, nowMs - Double(busy.time) < busyStale * 1000 {
            return !busy.open.contains("\(inbox)/\(entry.name)") && entry.mtime < busy.time - 500
        }
        return nowMs - Double(entry.mtime) >= settle * 1000
    }

    /// An inbox name from what the user typed or a device name: lowercase `[a-z0-9._-]`,
    /// spaces become dashes, no leading dot, at most 63 characters. May be empty.
    static func inboxName(_ raw: String) -> String {
        var out = ""
        for ch in raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if ch.isWhitespace {
                out.append("-")
            } else if ch.isASCII, ch.isLetter || ch.isNumber || ch == "." || ch == "_" || ch == "-" {
                out.append(ch)
            }
        }
        while out.hasPrefix(".") { out.removeFirst() }
        return String(out.prefix(63))
    }

    /// The inbox name for a host name: its first label, or "device".
    static func defaultInbox(hostname: String) -> String {
        let label = hostname.split(separator: ".", maxSplits: 1).first.map(String.init) ?? ""
        let name = inboxName(label)
        return name.isEmpty ? "device" : name
    }

    /// A name the server listed that is safe to use as a local file name.
    static func isUsableFileName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0")
    }

    /// `name`, or `name (2).ext`, `name (3).ext`, … for the first `taken` says is free.
    static func freeName(_ name: String, taken: (String) throws -> Bool) rethrows -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var candidate = name
        var n = 1
        while try taken(candidate) {
            n += 1
            candidate = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
        }
        return candidate
    }

    /// The server's address from the org's private resource named `drop`, or nil.
    /// Mirrors the desktop app: a web link, else (older servers) an HTTP resource's domain.
    @MainActor
    static func base(from resource: LauncherResource) -> String? {
        guard resource.isPrivate, resource.enabled,
            resource.name.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(resourceName)
                == .orderedSame
        else { return nil }
        var raw = resource.accessUrl ?? ""
        if raw.isEmpty, resource.mode == "http" {
            let host = resource.accessCopyValue.trimmingCharacters(in: .whitespaces)
            if !host.isEmpty, !host.contains("/"), !host.contains(" ") { raw = "https://" + host }
        }
        guard let url = URLComponents(string: raw), let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https", let host = url.host, !host.isEmpty
        else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        var path = url.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        return "\(scheme)://\(host)\(port)\(path)"
    }
}

/// Talks to one Drop server.
nonisolated final class DropClient: Sendable {
    let base: String
    private let session: URLSession

    init(base: String) {
        var base = base
        while base.hasSuffix("/") { base.removeLast() }
        self.base = base
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 3 * 60 * 60
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    private static let allowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    func url(_ parts: String...) -> URL {
        let path = parts.map { $0.addingPercentEncoding(withAllowedCharacters: Self.allowed) ?? $0 }
        // `base` came from a parsed URL, so this always parses.
        return URL(string: ([base] + path).joined(separator: "/"))!
    }

    private func check(_ response: URLResponse, _ ok: Set<Int>, _ what: String) throws {
        let code = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard ok.contains(code) else { throw DropError.http(code, what) }
    }

    private func request(_ url: URL, _ method: String, timeout: TimeInterval = 15) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        return request
    }

    // MARK: Listing

    private func list(_ dir: URL, _ what: String) async throws -> [DropEntry] {
        let target = URL(string: dir.absoluteString + "/?json")!
        let (data, response) = try await session.data(for: request(target, "GET"))
        try check(response, [200], what)
        return try JSONDecoder().decode(DropListing.self, from: data).paths
    }

    /// Every device's inbox, sorted.
    func inboxes() async throws -> [String] {
        try await list(URL(string: base)!, "List inboxes")
            .filter { $0.isDir && !$0.name.hasPrefix(".") }.map(\.name).sorted()
    }

    /// Files waiting in `inbox`, oldest first.
    func files(_ inbox: String) async throws -> [DropEntry] {
        try await list(url(inbox), "List \(inbox)")
            .filter { $0.isFile && !$0.name.hasPrefix(".") }.sorted { $0.mtime < $1.mtime }
    }

    /// Creates `inbox` if it's missing.
    func makeInbox(_ inbox: String) async throws {
        let (_, response) = try await session.data(for: request(url(inbox), "MKCOL"))
        // 405 or 409: it exists already.
        try check(response, [200, 201, 204, 405, 409], "Create inbox \(inbox)")
    }

    /// The upload list, or nil when the server has none or it can't be read.
    func busy() async -> DropBusyList? {
        let target = URL(string: base + "/.status/busy")!
        guard let result = try? await session.data(for: request(target, "GET")),
            (result.1 as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return DropBusyList.parse(String(decoding: result.0, as: UTF8.self))
    }

    func exists(_ inbox: String, _ name: String) async throws -> Bool {
        let (_, response) = try await session.data(for: request(url(inbox, name), "HEAD"))
        if (response as? HTTPURLResponse)?.statusCode == 404 { return false }
        try check(response, [200], "Check \(name)")
        return true
    }

    // MARK: Send

    /// Uploads `file` into `inbox` and returns the name it got there. `progress` gets bytes
    /// sent and the total, on a background queue.
    @discardableResult
    func send(
        _ file: URL, to inbox: String, name: String? = nil,
        progress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> String {
        let wanted = name ?? file.lastPathComponent
        guard DropRules.isUsableFileName(wanted) else { throw DropError.badName(wanted) }
        var finalName = wanted
        var n = 1
        let ext = (wanted as NSString).pathExtension
        let stem = (wanted as NSString).deletingPathExtension
        while try await exists(inbox, finalName) {
            n += 1
            finalName = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
        }
        let part = url(inbox, ".\(finalName).part")

        var put = request(part, "PUT", timeout: 120)
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, putResponse) = try await session.upload(
            for: put, fromFile: file, delegate: DropUploadProgress(progress))
        try check(putResponse, [200, 201, 204], "Upload \(finalName)")

        var move = request(part, "MOVE")
        move.setValue(url(inbox, finalName).absoluteString, forHTTPHeaderField: "Destination")
        let (_, moveResponse) = try await session.data(for: move)
        do {
            try check(moveResponse, [200, 201, 204], "Finish \(finalName)")
        } catch {
            _ = try? await session.data(for: request(part, "DELETE"))
            throw error
        }
        return finalName
    }

    // MARK: Receive

    func remoteHash(_ inbox: String, _ name: String) async throws -> String {
        let target = URL(string: url(inbox, name).absoluteString + "?hash")!
        let (data, response) = try await session.data(for: request(target, "GET"))
        try check(response, [200], "Checksum of \(name)")
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Downloads a file into a new temporary folder, checks it against the server's SHA-256
    /// and returns its URL, named like the original. The caller moves it, removes the folder
    /// and then calls `delete`.
    func fetch(_ inbox: String, _ name: String) async throws -> URL {
        guard DropRules.isUsableFileName(name) else { throw DropError.badName(name) }
        let want = try await remoteHash(inbox, name)
        let (temp, response) = try await session.download(for: request(url(inbox, name), "GET", timeout: 120))
        let fm = FileManager.default
        do {
            try check(response, [200], "Download \(name)")
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        let dir = fm.temporaryDirectory.appendingPathComponent("drop-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let local = dir.appendingPathComponent(name)
        try fm.moveItem(at: temp, to: local)
        let got = try await dropSHA256(of: local)
        guard got == want else {
            try? fm.removeItem(at: dir)
            throw DropError.hashMismatch(name)
        }
        return local
    }

    func delete(_ inbox: String, _ name: String) async throws {
        let (_, response) = try await session.data(for: request(url(inbox, name), "DELETE"))
        try check(response, [200, 204, 404], "Delete \(name)")
    }
}

/// SHA-256 of a file as lowercase hex, computed off the main thread.
nonisolated func dropSHA256(of file: URL) async throws -> String {
    try await Task.detached(priority: .utility) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }.value
}

private nonisolated final class DropUploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: (@Sendable (Int64, Int64) -> Void)?

    init(_ report: (@Sendable (Int64, Int64) -> Void)?) {
        self.report = report
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64, totalBytesExpectedToSend: Int64
    ) {
        report?(totalBytesSent, totalBytesExpectedToSend)
    }
}
