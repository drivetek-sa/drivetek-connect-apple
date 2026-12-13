import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// "Drivetek Connect" in the share sheet: sends the shared files, photos and videos to another
// device's Drop inbox. The app leaves the org's Drop server and the inboxes in the App Group
// (DropShareStore); this extension uploads with the same DropClient, so the server and the
// other devices see an ordinary Drop send. The tunnel must be up, as for any Drop send.

@objc(ShareViewController)
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.load() }
    }
}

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
            problem = "Drop is turned off. Turn it on in Drivetek Connect › Settings."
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
            if let file = try? await Self.copyFile(provider, into: workDir) {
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
    }

    private static func size(of file: URL) -> Int64 {
        Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    // MARK: Attachments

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

struct ShareView: View {
    @ObservedObject var model: ShareModel

    /// Drivetek teal, the app's accent color (#00B8A9).
    private static let accent = Color(red: 0, green: 184 / 255, blue: 169 / 255)

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.loading {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Preparing…").foregroundStyle(.secondary)
                        }
                    } else if !model.status.isEmpty {
                        Text(model.status).foregroundStyle(.secondary)
                    }
                    if model.sending { ProgressView(value: model.progress) }
                    if let problem = model.problem {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                if !model.targets.isEmpty {
                    Section("Send to") {
                        ForEach(model.targets, id: \.self) { inbox in
                            Button {
                                Task { await model.send(to: inbox) }
                            } label: {
                                Label(inbox, systemImage: "laptopcomputer.and.iphone")
                            }
                        }
                    }
                    .disabled(model.sending || model.files.isEmpty)
                }
            }
            .navigationTitle("Drop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancel() }.disabled(model.sending)
                }
            }
        }
        .tint(Self.accent)
    }
}
