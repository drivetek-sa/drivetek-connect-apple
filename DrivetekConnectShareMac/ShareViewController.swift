import AppKit
import SwiftUI

// "Drivetek Connect" in the Mac's Share menu (Finder, Photos, Safari…): sends the shared files
// to another device's Drop inbox. The work is ShareModel's (Shared/Drop/DropShareModel.swift,
// shared with the iOS share extension); this is the Mac sheet around it.

@objc(ShareViewController)
final class ShareViewController: NSViewController {
    private var model: ShareModel?

    override func loadView() {
        let model = ShareModel(context: extensionContext)
        self.model = model
        let host = NSHostingView(rootView: ShareView(model: model))
        host.frame = NSRect(origin: .zero, size: ShareView.size)
        view = host
        preferredContentSize = ShareView.size
        Task { await model.load() }
    }
}

struct ShareView: View {
    static let size = CGSize(width: 380, height: 420)

    @ObservedObject var model: ShareModel

    /// Drivetek teal, the app's accent color (#00B8A9).
    private static let accent = Color(red: 0, green: 184 / 255, blue: 169 / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Send with Drop", systemImage: "paperplane")
                .font(.headline)

            VStack(alignment: .leading, spacing: 8) {
                if model.loading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Preparing…").foregroundStyle(.secondary)
                    }
                } else if !model.status.isEmpty {
                    Text(model.status).foregroundStyle(.secondary)
                }
                if model.sending { ProgressView(value: model.progress) }
                if let problem = model.problem {
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !model.targets.isEmpty {
                Text("Send to")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                List(model.targets, id: \.self) { inbox in
                    Button {
                        Task { await model.send(to: inbox) }
                    } label: {
                        Label(inbox, systemImage: "laptopcomputer.and.iphone")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
                .listStyle(.bordered(alternatesRowBackgrounds: false))
                .disabled(model.sending || model.files.isEmpty)
            } else {
                Spacer()
            }

            HStack {
                Spacer()
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.sending)
            }
        }
        .padding(16)
        .frame(width: Self.size.width, height: Self.size.height)
        .tint(Self.accent)
    }
}
