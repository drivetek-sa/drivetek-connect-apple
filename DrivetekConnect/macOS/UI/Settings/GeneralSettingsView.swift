import SwiftUI
import AppKit

/// App-wide settings for this Mac. Unlike `ConnectionSettingsView`, these are the same for
/// every organization and account.
struct GeneralSettingsView: View {
    @ObservedObject var configManager: ConfigManager
    @ObservedObject var tunnelManager: TunnelManager
    @StateObject private var launchAtLoginManager = LaunchAtLoginManager()
    @State private var showLaunchAtLoginErrorAlert = false
    @AppStorage(PrivateResourcesPreferences.showInMenuKey) private var showsResourcesInMenu = true
    @AppStorage(DropPreferences.enabledKey) private var dropEnabled = true
    @AppStorage(DropPreferences.inboxKey) private var dropInbox = ""
    /// The inbox name being typed; saved on Return or when the window closes, so partial
    /// names never become inboxes on the server.
    @State private var dropInboxDraft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Form {
                    Section(header: Text("Startup")) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Start at Login")
                                    .font(.system(size: 13))
                                Text("Automatically open Drivetek Connect when you log in to your Mac.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { launchAtLoginManager.isEnabled },
                                set: { newValue in
                                    launchAtLoginManager.setEnabled(newValue)
                                    if launchAtLoginManager.errorMessage != nil {
                                        showLaunchAtLoginErrorAlert = true
                                    }
                                }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                        }
                    }

                    Section(header: Text("Menu")) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Show Resources")
                                    .font(.system(size: 13))
                                Text("List the private resources you can access in the menu bar menu.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $showsResourcesInMenu)
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                    }

                    Section(header: Text("Drop")) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Drop")
                                    .font(.system(size: 13))
                                Text("Send files to your other devices and receive theirs in Downloads, when the organization has a private resource named “drop”.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $dropEnabled)
                                .toggleStyle(.switch)
                                .labelsHidden()
                        }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Inbox Name")
                                    .font(.system(size: 13))
                                Text("Other devices send to this name. Press Return to save.")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            TextField("", text: $dropInboxDraft, prompt: Text(DropModel.defaultInbox))
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 160)
                                .onSubmit(saveDropInbox)
                        }
                        .disabled(!dropEnabled)
                    }

                    OnDemandActivationSection(
                        configManager: configManager,
                        tunnelManager: tunnelManager
                    )

                    BlockPageTrustSection(manager: tunnelManager.blockPageTrust)
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .alert("Start at Login", isPresented: $showLaunchAtLoginErrorAlert) {
            Button("OK", role: .cancel) {
                launchAtLoginManager.errorMessage = nil
            }
        } message: {
            Text(launchAtLoginManager.errorMessage ?? "Unable to update the Start at Login setting.")
        }
        .onAppear {
            launchAtLoginManager.refresh()
            dropInboxDraft = dropInbox
        }
        .onDisappear(perform: saveDropInbox)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLoginManager.refresh()
        }
    }

    private func saveDropInbox() {
        let name = DropRules.inboxName(dropInboxDraft)
        dropInboxDraft = name
        if name != dropInbox { dropInbox = name }
    }
}
