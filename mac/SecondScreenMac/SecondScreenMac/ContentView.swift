import SwiftUI

struct ContentView: View {
    @StateObject private var streamController = StreamController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Second Screen – Mac Server")
                .font(.title2)
                .bold()

            Text("Status: \(streamController.statusText)")

            if streamController.isStreaming {
                Text("Virtual display active (looks like \(String(streamController.virtualDisplayPointWidth))x\(String(streamController.virtualDisplayPointHeight))). Drag windows to it, or arrange it in System Settings → Displays.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if streamController.hasTouchPermission {
                Text("Touch control: ready")
                    .foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("Touch control needs the Accessibility permission.")
                        .foregroundStyle(.orange)
                    Button("Open Settings") {
                        openAccessibilitySettings()
                    }
                    Button("Check Again") {
                        streamController.refreshTouchPermission()
                    }
                }
            }

            Text("On the phone, type one of these addresses (port \(String(streamController.serverPort))):")
                .foregroundStyle(.secondary)

            ForEach(streamController.localAddresses, id: \.self) { address in
                Text(address)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }

            HStack {
                Button("Start") {
                    Task { await streamController.startStreaming() }
                }
                .disabled(streamController.isStreaming)

                Button("Stop") {
                    Task { await streamController.stopStreaming() }
                }
                .disabled(!streamController.isStreaming)

                Button("Refresh IP") {
                    streamController.refreshLocalAddresses()
                }
            }
        }
        .padding(20)
        .frame(minWidth: 440, minHeight: 260, alignment: .topLeading)
        .onAppear {
            streamController.refreshLocalAddresses()
        }
    }

    private func openAccessibilitySettings() {
        let settingsAddress = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        if let settingsURL = URL(string: settingsAddress) {
            NSWorkspace.shared.open(settingsURL)
        }
    }
}

#Preview {
    ContentView()
}
