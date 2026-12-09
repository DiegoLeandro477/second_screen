import SwiftUI

struct ContentView: View {
    @StateObject private var streamController = StreamController()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Second Screen – Mac Server")
                .font(.title2)
                .bold()

            Text("Status: \(streamController.statusText)")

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
}

#Preview {
    ContentView()
}
