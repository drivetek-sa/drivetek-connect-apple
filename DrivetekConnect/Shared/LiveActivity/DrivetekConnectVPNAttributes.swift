import ActivityKit
import Foundation

nonisolated struct DrivetekConnectVPNAttributes: ActivityAttributes {
    nonisolated struct ContentState: Codable, Hashable {
        var statusText: String
    }

    var organizationName: String
}
