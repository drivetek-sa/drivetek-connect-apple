import Foundation

/// What the share extension needs from the app, kept in the App Group. The extension can't
/// sign in or ask the org for its resources, so the app leaves the Drop server it found, this
/// device's inbox and the other inboxes here whenever it learns them. The extension then
/// talks to that server itself, through the tunnel when it is up.
nonisolated struct DropShareSnapshot: Codable, Equatable, Sendable {
    /// The server, user and org `base` belongs to (DropModel's scope).
    var scope: String?
    /// The org's Drop server, or nil when it has none or none was found yet.
    var base: String?
    /// This device's inbox, left out of the targets.
    var inbox: String
    /// Every inbox on the server, as last listed.
    var inboxes: [String]
    var enabled: Bool
}

nonisolated enum DropShareStore {
    static let appGroupID = "group.sa.drivetek.connect"
    private static let snapshotKey = "dropShareSnapshot"
    private static let lastTargetKey = "dropShareLastTarget"

    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupID) }

    static func load() -> DropShareSnapshot? {
        guard let data = defaults?.data(forKey: snapshotKey) else { return nil }
        return try? JSONDecoder().decode(DropShareSnapshot.self, from: data)
    }

    static func save(_ snapshot: DropShareSnapshot) {
        guard load() != snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: snapshotKey)
    }

    /// The inbox the share sheet sent to last, listed first next time.
    static var lastTarget: String? {
        get { defaults?.string(forKey: lastTargetKey) }
        set { defaults?.set(newValue, forKey: lastTargetKey) }
    }
}
