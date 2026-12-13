import AppIntents
import SwiftUI
import WidgetKit

struct DrivetekConnectVPNControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(
            kind: VPNWidgetStatusStore.controlKind,
            provider: DrivetekConnectVPNControlValueProvider()
        ) { isOn in
            ControlWidgetToggle(
                "Connect Drivetek",
                isOn: isOn,
                action: ToggleDrivetekConnectVPNControlIntent()
            ) { isOn in
                Label(
                    isOn ? "Connected" : "Disconnected",
                    image: "DrivetekConnectSymbol"
                )
            }
        }
        .displayName("Connect Drivetek")
        .description("Connect or disconnect Drivetek Connect.")
    }
}

struct DrivetekConnectVPNControlValueProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        VPNWidgetStatusStore.read().showsDisconnectButton
    }
}
