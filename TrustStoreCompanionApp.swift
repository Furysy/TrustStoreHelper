import SwiftUI

@main
struct TrustStoreCompanionApp: App {
    @StateObject private var bridge = UsbHttpServer()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            DeviceTelemetryView(bridge: bridge)
                .onAppear {
                    bridge.start()
                }
                .onOpenURL { url in
                    bridge.handleImportURL(url)
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .active {
                        bridge.scanAndImportPendingFiles()
                        PhotoDeleteHandler.shared.checkAndProcessPendingDelete()
                    }
                }
        }
    }
}
