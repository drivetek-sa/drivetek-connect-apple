import SwiftUI
import WidgetKit

@main
struct DrivetekConnectLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        DrivetekConnectVPNLiveActivity()
        DrivetekConnectVPNWidget()
        DrivetekConnectVPNControl()
    }
}
