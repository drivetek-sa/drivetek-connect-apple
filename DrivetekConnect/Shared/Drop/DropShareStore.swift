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

    static func load() -> DropShareSnapshot? {
        guard let data = data(snapshotKey) else { return nil }
        return try? JSONDecoder().decode(DropShareSnapshot.self, from: data)
    }

    static func save(_ snapshot: DropShareSnapshot) {
        guard load() != snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        setData(data, snapshotKey)
    }

    /// The inbox the share sheet sent to last, listed first next time.
    static var lastTarget: String? {
        get { string(lastTargetKey) }
        set { setString(newValue, lastTargetKey) }
    }

    #if os(macOS)
    // The Mac app isn't sandboxed and its share extension is, so a suite's user defaults could
    // land in two different places (~/Library/Preferences and the group container). Plain
    // files in the group container are the same for both. The group is the team-prefixed
    // one: the Developer ID profiles allow `8747CCQ38T.*`, and the share extension's has no
    // `group.sa.drivetek.connect` (only the developer portal can add it).
    private static let macGroupID = "8747CCQ38T.sa.drivetek.connect"

    private static var folder: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: macGroupID)?
            .appendingPathComponent("Drop", isDirectory: true)
    }

    private static func data(_ key: String) -> Data? {
        guard let folder else { return nil }
        return try? Data(contentsOf: folder.appendingPathComponent(key))
    }

    private static func setData(_ data: Data?, _ key: String) {
        guard let folder else { return }
        let file = folder.appendingPathComponent(key)
        guard let data else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    private static func string(_ key: String) -> String? {
        data(key).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func setString(_ value: String?, _ key: String) {
        setData(value.map { Data($0.utf8) }, key)
    }
    #else
    private static var defaults: UserDefaults? { UserDefaults(suiteName: appGroupID) }

    private static func data(_ key: String) -> Data? { defaults?.data(forKey: key) }
    private static func setData(_ data: Data, _ key: String) { defaults?.set(data, forKey: key) }
    private static func string(_ key: String) -> String? { defaults?.string(forKey: key) }
    private static func setString(_ value: String?, _ key: String) { defaults?.set(value, forKey: key) }
    #endif
}
