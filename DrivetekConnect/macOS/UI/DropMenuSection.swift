import AppKit
import SwiftUI

/// The menu's Drop section: send files to the org's other devices, and the latest files this
/// Mac received (saved in Downloads). Shown only while Drop is available: switched on,
/// connected, and the org has a private resource named `drop`.
struct DropMenuSection: View {
    @ObservedObject var model: DropModel
    let controller: MenuSubmenuController
    let dismissMenu: () -> Void

    static let sendSubmenuID = "dropSend"
    /// Received files listed in the menu itself.
    static let recentShown = 3

    private var sendTitle: String {
        if let inbox = model.sendingTo { return "Sending to \(inbox)…" }
        return "Send File To"
    }

    var body: some View {
        MenuSectionHeader(title: "Drop")
        MenuSubmenuItem(
            id: Self.sendSubmenuID,
            title: sendTitle,
            isLoading: model.sendingTo != nil,
            controller: controller
        ) {
            DropSendSubmenu(model: model) { inbox in
                dismissMenu()
                DropSending.chooseAndSend(model: model, to: inbox)
            }
        }
        ForEach(model.receivedPresent.prefix(Self.recentShown)) { item in
            MenuItem(title: item.name, shortcut: DropSending.ago(item.date)) {
                dismissMenu()
                NSWorkspace.shared.activateFileViewerSelecting([item.url])
            }
        }
        if let waiting = model.waitingHere, waiting > 0 {
            MenuLabel(text: waiting == 1 ? "1 file arriving" : "\(waiting) files arriving")
        }
    }
}

/// The devices to send to, with how many files each has yet to collect.
struct DropSendSubmenu: View {
    @ObservedObject var model: DropModel
    let send: (String) -> Void

    var body: some View {
        if model.targets.isEmpty {
            MenuLabel(text: "No other devices yet", inset: false)
        }
        ForEach(model.targets) { inbox in
            MenuItem(title: inbox.name, shortcut: waitingText(inbox)) {
                send(inbox.name)
            }
            .disabled(model.sendingTo != nil)
        }
        if let error = model.lastError {
            MenuSeparator()
            MenuLabel(text: error, systemImage: "exclamationmark.triangle.fill", tint: .orange)
        }
        MenuSeparator()
        MenuItem(title: "Open \(DropModel.saveFolder.lastPathComponent)") {
            NSWorkspace.shared.open(DropModel.saveFolder)
        }
        MenuLabel(text: "This Mac receives as “\(model.myInbox)”.")
    }

    private func waitingText(_ inbox: DropInbox) -> String? {
        guard let waiting = inbox.waiting, waiting > 0 else { return nil }
        return "\(waiting) waiting"
    }
}

@MainActor
enum DropSending {
    /// Asks for files with the open panel, titled with the device so it's clear where they
    /// go, sends them and posts the outcome as a notification.
    static func chooseAndSend(model: DropModel, to inbox: String) {
        // A menu bar app isn't active, and the panel would open behind other windows.
        NSApp.activate()
        let panel = NSOpenPanel()
        panel.title = "Send to \(inbox)"
        panel.message = "Choose files to send to \(inbox) with Drop."
        panel.prompt = "Send"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        Task {
            let sent = await model.send(urls, to: inbox)
            if sent == urls.count {
                let what = sent == 1 ? urls[0].lastPathComponent : "\(sent) files"
                await DropModel.post(title: "Sent to \(inbox)", body: what)
            } else {
                await DropModel.post(
                    title: "Could not send to \(inbox)",
                    body: (sent > 0 ? "Sent \(sent) of \(urls.count). " : "") + (model.lastError ?? ""))
            }
        }
    }

    /// "just now", "5 min ago", "3 h ago", "2 d ago".
    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) d ago"
    }
}
