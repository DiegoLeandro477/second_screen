import Foundation
import Combine

/// Connects the three parts of the pipeline and exposes state to the UI:
///
///     ScreenCapturer  ->  VideoEncoder  ->  NetworkServer  ->  phone
@MainActor
final class StreamController: ObservableObject {
    @Published var statusText = "Stopped"
    @Published var isStreaming = false
    @Published var localAddresses: [String] = []

    let serverPort: UInt16 = 50505
    private let framesPerSecond = 30
    private let bitRate = 8_000_000 // 8 Mbit/s

    private var screenCapturer: ScreenCapturer?
    private var videoEncoder: VideoEncoder?
    private var networkServer: NetworkServer?

    func refreshLocalAddresses() {
        localAddresses = LocalNetworkAddresses.currentIPv4Addresses()
    }

    func startStreaming() async {
        guard !isStreaming else { return }
        statusText = "Starting..."

        do {
            let capturer = ScreenCapturer()
            let captureSize = try await capturer.prepare(framesPerSecond: framesPerSecond)
            let encoder = try VideoEncoder(width: captureSize.width, height: captureSize.height,
                                           framesPerSecond: framesPerSecond, bitRate: bitRate)
            let server = NetworkServer(port: serverPort)

            let updateStatus: @Sendable (String) -> Void = { [weak self] text in
                Task { @MainActor in self?.statusText = text }
            }
            Self.connectPipeline(capturer: capturer, encoder: encoder, server: server,
                                 captureSize: captureSize, updateStatus: updateStatus)

            try server.start()
            try await capturer.startCapture()

            screenCapturer = capturer
            videoEncoder = encoder
            networkServer = server
            isStreaming = true
            refreshLocalAddresses()
        } catch {
            statusText = "Error: \(error.localizedDescription)"
        }
    }

    func stopStreaming() async {
        await screenCapturer?.stop()
        videoEncoder?.stop()
        networkServer?.stop()
        screenCapturer = nil
        videoEncoder = nil
        networkServer = nil
        isStreaming = false
        statusText = "Stopped"
    }

    /// "nonisolated" on purpose: these closures run on background queues
    /// (capture queue, encoder queue, network queue), never on the main thread.
    private nonisolated static func connectPipeline(
        capturer: ScreenCapturer,
        encoder: VideoEncoder,
        server: NetworkServer,
        captureSize: ScreenCapturer.CaptureSize,
        updateStatus: @escaping @Sendable (String) -> Void
    ) {
        // 1. Each new screen image goes to the encoder.
        capturer.onPixelBuffer = { [weak encoder] pixelBuffer, presentationTime in
            encoder?.encode(pixelBuffer: pixelBuffer, presentationTime: presentationTime)
        }
        capturer.onStopped = { error in
            updateStatus("Capture stopped: \(error.localizedDescription)")
        }

        // 2. Each encoded frame goes to the network.
        encoder.onEncodedFrame = { [weak server] encodedFrame in
            guard let server else { return }
            if let sequenceParameterSet = encodedFrame.sequenceParameterSet,
               let pictureParameterSet = encodedFrame.pictureParameterSet {
                server.send(MessageBuilder.buildMessage(type: .sequenceParameterSet, payload: sequenceParameterSet),
                            kind: .essential)
                server.send(MessageBuilder.buildMessage(type: .pictureParameterSet, payload: pictureParameterSet),
                            kind: .essential)
            }
            let frameMessageType: MessageType = encodedFrame.isKeyFrame ? .videoKeyFrame : .videoDeltaFrame
            server.send(MessageBuilder.buildMessage(type: frameMessageType, payload: encodedFrame.annexBData),
                        kind: encodedFrame.isKeyFrame ? .keyFrame : .deltaFrame)
        }

        // 3. When a phone connects: send the video size and start with a key frame.
        server.onClientConnected = { [weak server, weak encoder] in
            server?.send(MessageBuilder.buildVideoSizeMessage(width: captureSize.width, height: captureSize.height),
                         kind: .essential)
            encoder?.requestKeyFrame()
        }
        server.onKeyFrameNeeded = { [weak encoder] in
            encoder?.requestKeyFrame()
        }
        server.onStatusChanged = updateStatus
    }
}
