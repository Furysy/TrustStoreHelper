import SwiftUI

struct DeviceTelemetryView: View {
    @ObservedObject var bridge: UsbHttpServer

    private var formattedCountdown: String {
        let mins = bridge.remainingSeconds / 60
        let secs = bridge.remainingSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    var body: some View {
        NavigationView {
            List {
                Section("TRUST STORE USB Bridge") {
                    LabeledContent("Status", value: bridge.statusText)
                    LabeledContent("Photos Permission", value: bridge.photoAuth)
                    LabeledContent("Imported Items", value: "\(bridge.importedCount) / \(bridge.totalCount)")
                    LabeledContent("Max File Limit", value: "2.0 GB (Photos + Videos + Albums)")
                    if !bridge.lastError.isEmpty {
                        LabeledContent("Last Error", value: bridge.lastError)
                    }

                    if bridge.acceptEnabled {
                        HStack {
                            Label("USB Import Open: \(formattedCountdown)", systemImage: "lock.open.fill")
                                .foregroundColor(.green)
                            Spacer()
                            Button("Close Now", role: .destructive) {
                                bridge.disableAccept()
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        Button {
                            bridge.enableAcceptForTenMinutes()
                        } label: {
                            Label("السماح باستيراد الوسائط عبر USB (10 دقائق)", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button {
                        bridge.scanAndImportPendingFiles()
                    } label: {
                        Label(
                            bridge.isScanning ? "جاري المزامنة..." : "مزامنة/استيراد الآن",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                    }
                    .buttonStyle(.bordered)
                    .disabled(bridge.isScanning)
                }
                Section("USB Pairing Token (Optional Header)") {
                    Text(bridge.pairingToken)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
                Section("Device Specs") {
                    LabeledContent("Name", value: UIDevice.current.name)
                    LabeledContent("System", value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                    LabeledContent("Model", value: UIDevice.current.model)
                }
            }
            .navigationTitle("TRUST STORE Companion")
        }
    }
}
