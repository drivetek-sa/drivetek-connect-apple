import SwiftUI
import UIKit

// "Drivetek Connect" in the iOS share sheet: sends the shared files, photos and videos to
// another device's Drop inbox. The work is ShareModel's (Shared/Drop/DropShareModel.swift,
// shared with the Mac's share extension); this is the iOS sheet around it.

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
