import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// The Drop tab: send files to the org's other devices and see what arrived. The app collects
/// this device's inbox every few seconds while it's open and connected; received files are in
/// Files › On My iPhone › Drivetek Connect.
struct DropView: View {
    @ObservedObject var model: DropModel
    var splitLeadingInset: Bool = false

    @State private var target: String?
    @State private var showsFileImporter = false
    @State private var showsPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var preview: URL?
    @State private var sentMessage: String?
    @State private var inboxDraft = ""
    @FocusState private var inboxFieldFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                if let reason = model.unavailableReason {
                    Section {
                        Label(reason, systemImage: "tray")
                            .foregroundStyle(.secondary)
                        if let error = model.lastError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                } else {
                    sendSection
                    receivedSection
                }
                deviceSection
            }
            .navigationTitle("Drop")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await model.refreshNow() }
            .fileImporter(
                isPresented: $showsFileImporter, allowedContentTypes: [.item],
                allowsMultipleSelection: true
            ) { result in
                guard let inbox = target, case let .success(urls) = result else { return }
                send(urls, to: inbox, cleanUp: false)
            }
            .photosPicker(
                isPresented: $showsPhotoPicker, selection: $photoItems, maxSelectionCount: 20,
                preferredItemEncoding: .current
            )
            .onChange(of: photoItems) { _, items in
                guard !items.isEmpty, let inbox = target else { return }
                photoItems = []
                Task { await sendPhotos(items, to: inbox) }
            }
            .quickLookPreview($preview)
            .alert(
                "Drop", isPresented: Binding(get: { sentMessage != nil }, set: { if !$0 { sentMessage = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(sentMessage ?? "")
            }
        }
        .splitPaneLeadingInset(splitLeadingInset)
        .task { await model.refreshNow() }
    }

    // MARK: Sections

    private var sendSection: some View {
        Section {
            if model.targets.isEmpty {
                Text("No other devices yet. A device appears here once it has an inbox.")
                    .foregroundStyle(.secondary)
            }
            ForEach(model.targets) { inbox in
                Menu {
                    Button {
                        target = inbox.name
                        showsPhotoPicker = true
                    } label: {
                        Label("Photos and Videos", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        target = inbox.name
                        showsFileImporter = true
                    } label: {
                        Label("Files", systemImage: "folder")
                    }
                } label: {
                    targetRow(inbox)
                }
                .disabled(model.sendingTo != nil)
            }
            if let error = model.lastError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Send To")
        } footer: {
            Text("Files wait on the server until the device collects them.")
        }
    }

    private func targetRow(_ inbox: DropInbox) -> some View {
        HStack {
            Label(inbox.name, systemImage: "laptopcomputer.and.iphone")
                .foregroundStyle(.primary)
            Spacer()
            if model.sendingTo == inbox.name {
                if let progress = model.sendProgress {
                    ProgressView(value: progress)
                        .frame(width: 80)
                } else {
                    ProgressView()
                }
            } else if let waiting = inbox.waiting, waiting > 0 {
                Text("\(waiting) not collected")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var receivedSection: some View {
        let items = model.receivedPresent
        Section {
            if items.isEmpty {
                Text("Nothing received yet.")
                    .foregroundStyle(.secondary)
            }
            ForEach(items) { item in
                Button {
                    preview = item.url
                } label: {
                    HStack {
                        Label(item.name, systemImage: "doc")
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Text(item.date, format: .relative(presentation: .named))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .contextMenu {
                    ShareLink(item: item.url)
                }
            }
        } header: {
            HStack {
                Text("Received")
                if let waiting = model.waitingHere, waiting > 0 {
                    Spacer()
                    Text("\(waiting) arriving")
                }
            }
        } footer: {
            Text("Saved in Files › On My iPhone › Drivetek Connect. The app collects while it's open.")
        }
    }

    private var deviceSection: some View {
        Section {
            Toggle("Drop", isOn: $model.isEnabled)
            HStack {
                Text("Inbox")
                TextField(DropModel.defaultInbox, text: $inboxDraft)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($inboxFieldFocused)
                    .submitLabel(.done)
                    .onSubmit(saveInbox)
            }
        } header: {
            Text("This Device")
        } footer: {
            Text("Other devices send to “\(model.myInbox)”. Use the same name as before to keep receiving what was sent there.")
        }
        .onAppear { inboxDraft = model.inboxSetting }
        .onChange(of: inboxFieldFocused) { _, focused in
            if !focused { saveInbox() }
        }
    }

    private func saveInbox() {
        let name = DropRules.inboxName(inboxDraft)
        inboxDraft = name
        model.inboxSetting = name
    }

    // MARK: Sending

    private func send(_ urls: [URL], to inbox: String, cleanUp: Bool) {
        Task {
            let sent = await model.send(urls, to: inbox)
            if cleanUp {
                for url in urls { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            }
            if sent == urls.count {
                sentMessage = sent == 1 ? "Sent \(urls[0].lastPathComponent) to \(inbox)." : "Sent \(sent) files to \(inbox)."
            } else {
                sentMessage = "Sent \(sent) of \(urls.count) to \(inbox). \(model.lastError ?? "")"
            }
        }
    }

    private func sendPhotos(_ items: [PhotosPickerItem], to inbox: String) async {
        var urls: [URL] = []
        for item in items {
            if let picked = try? await item.loadTransferable(type: DropPickedFile.self) {
                urls.append(picked.url)
            }
        }
        guard !urls.isEmpty else {
            sentMessage = "Could not read the selected items."
            return
        }
        send(urls, to: inbox, cleanUp: true)
    }
}

/// A photo or video copied out of the library into its own temporary folder, keeping its name.
nonisolated struct DropPickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try copy($0.file) }
        FileRepresentation(importedContentType: .image) { try copy($0.file) }
        FileRepresentation(importedContentType: .data) { try copy($0.file) }
    }

    private static func copy(_ file: URL) throws -> DropPickedFile {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("drop-send-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(file.lastPathComponent)
        try fm.copyItem(at: file, to: target)
        return DropPickedFile(url: target)
    }
}
