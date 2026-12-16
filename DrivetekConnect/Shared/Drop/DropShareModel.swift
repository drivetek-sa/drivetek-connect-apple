import Combine
import Foundation
import UniformTypeIdentifiers

// "Drivetek Connect" in the share sheet, on iOS and macOS: sends the shared files, photos and
// videos to another device's Drop inbox. The app leaves the org's Drop server and the inboxes
// in the App Group (DropShareStore); the extension uploads with the same DropClient, so the
// server and the other devices see an ordinary Drop send. The tunnel must be up, as for any
// Drop send. Each extension wraps this model in its own sheet (ShareViewController.swift in
// DrivetekConnectShareiOS and DrivetekConnectShareMac).

@MainActor
final class ShareModel: ObservableObject {
    @Published private(set) var targets: [String] = []
    @Published private(set) var files: [URL] = []
    @Published private(set) var status = "Preparing…"
    @Published private(set) var progress: Double = 0
    @Published private(set) var sending = false
    @Published private(set) var problem: String?
    @Published private(set) var loading = true

    private weak var context: NSExtensionContext?
    private let workDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("share-\(UUID().uuidString)", isDirectory: true)
    private var client: DropClient?
    /// Shared files read where they are (Finder's, on the Mac), released when the sheet closes.
    private var scoped: [URL] = []

    init(context: NSExtensionContext?) {
        self.context = context
    }

    private var totalBytes: Int64 { files.reduce(0) { $0 + Self.size(of: $1) } }

    func load() async {
        defer { loading = false }
        guard let snapshot = DropShareStore.load(), snapshot.scope != nil else {
            problem = "Sign in to Drivetek Connect and connect once, so Drop can find your organization's server."
            status = ""
            return
        }
        guard snapshot.enabled else {
            problem = "Drop is turned off. Turn it on in Drivetek Connect's settings."
            status = ""
            return
        }
        guard let base = snapshot.base else {
            problem = "This organization has no Drop server yet, or Drivetek Connect hasn't found it: open the app and connect."
            status = ""
            return
        }
        let client = DropClient(base: base)
        self.client = client

        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let providers = (context?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        var skipped = 0
        for provider in providers {
            if let file = try? await Self.sharedFile(provider, into: workDir) {
                if !file.path.hasPrefix(workDir.path), file.startAccessingSecurityScopedResource() {
                    scoped.append(file)
                }
                files.append(file)
            } else {
                skipped += 1
            }
        }

        // A fresh list also shows whether the server can be reached; the saved one is the
        // fallback for the names.
        var names = snapshot.inboxes
        do {
            names = try await client.inboxes()
        } catch {
            problem = "Can't reach the Drop server (\(error.localizedDescription)). Connect in Drivetek Connect, then share again."
        }
        var list = names.filter { $0 != snapshot.inbox }
        if let last = DropShareStore.lastTarget, let i = list.firstIndex(of: last) {
            list.insert(list.remove(at: i), at: 0)
        }
        targets = list

        if files.isEmpty {
            status = "Nothing here can be sent as a file."
        } else {
            let count = files.count == 1 ? files[0].lastPathComponent : "\(files.count) items"
            status = "\(count), \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))"
            if skipped > 0 { status += " (\(skipped) couldn't be read)" }
        }
    }

    func send(to inbox: String) async {
        guard let client, !files.isEmpty, !sending else { return }
        sending = true
        problem = nil
        DropShareStore.lastTarget = inbox
        let total = max(totalBytes, 1)
        var done: Int64 = 0
        for (index, file) in files.enumerated() {
            status = files.count == 1 ? "Sending to \(inbox)…" : "Sending \(index + 1) of \(files.count) to \(inbox)…"
            let before = done
            do {
                try await client.send(file, to: inbox) { sent, _ in
                    Task { @MainActor in self.progress = Double(before + sent) / Double(total) }
                }
            } catch {
                problem = "\(file.lastPathComponent): \(error.localizedDescription)"
                status = index == 0 ? "Nothing was sent." : "\(index) of \(files.count) sent to \(inbox)."
                sending = false
                return
            }
            done += Self.size(of: file)
        }
        progress = 1
        status = "Sent to \(inbox)"
        cleanUp()
        try? await Task.sleep(for: .milliseconds(600))
        context?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    func cancel() {
        cleanUp()
        context?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func cleanUp() {
        try? FileManager.default.removeItem(at: workDir)
        scoped.forEach { $0.stopAccessingSecurityScopedResource() }
        scoped = []
    }

    private static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    // MARK: Attachments

    /// The file to send for a shared item: a file Finder shares as itself, else a copy in `dir`.
    nonisolated private static func sharedFile(_ provider: NSItemProvider, into dir: URL) async throws -> URL {
        #if os(macOS)
        // Finder shares file URLs and nothing else. Send those where they are; a folder can't
        // be sent.
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
            let url = try? await fileURL(provider)
        {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw CocoaError(.fileReadUnsupportedScheme)
            }
            return url
        }
        #endif
        return try await copyFile(provider, into: dir)
    }

    #if os(macOS)
    nonisolated private static func fileURL(_ provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                if let url = item as? URL, url.isFileURL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil),
                    url.isFileURL
                {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                }
            }
        }
    }
    #endif

    /// Copies a shared item into `dir` and returns the copy. Tries the provider's concrete
    /// data types first (a photo's original HEIC or JPEG, a file's own type).
    nonisolated private static func copyFile(_ provider: NSItemProvider, into dir: URL) async throws -> URL {
        let types = provider.registeredTypeIdentifiers
        let concrete = types.filter { UTType($0)?.conforms(to: .data) == true }
        for type in concrete + types.filter({ !concrete.contains($0) }) {
            if let url = try? await copyRepresentation(provider, type: type, into: dir) { return url }
        }
        throw CocoaError(.fileReadUnknown)
    }

    nonisolated private static func copyRepresentation(
        _ provider: NSItemProvider, type: String, into dir: URL
    ) async throws -> URL {
        // Read before the handler, which runs on another queue: the provider isn't Sendable.
        let suggested = provider.suggestedName
        return try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                do {
                    // The provided file is deleted when this handler returns: copy it now. A
                    // folder per item keeps two items with the same name apart.
                    let sub = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
                    let target = sub.appendingPathComponent(fileName(suggested, url: url, type: type))
                    try FileManager.default.copyItem(at: url, to: target)
                    continuation.resume(returning: target)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// The item's suggested name with an extension, else the provided file's name. Never a
    /// hidden name: the server keeps those for itself.
    nonisolated private static func fileName(_ suggestedName: String?, url: URL, type: String) -> String {
        var name = url.lastPathComponent
        if let suggested = suggestedName?.replacingOccurrences(of: "/", with: "-"), !suggested.isEmpty {
            if !(suggested as NSString).pathExtension.isEmpty {
                name = suggested
            } else {
                let ext = url.pathExtension.isEmpty ? (UTType(type)?.preferredFilenameExtension ?? "") : url.pathExtension
                name = ext.isEmpty ? suggested : "\(suggested).\(ext)"
            }
        }
        while name.hasPrefix(".") { name.removeFirst() }
        return name.isEmpty ? "shared" : name
    }
}
