import Foundation
import Combine

/// Connects the parts of the pipeline and exposes state to the UI:
///
///     VirtualDisplayManager (fake monitor)
///         -> ScreenCapturer  ->  VideoEncoder  ->  NetworkServer  ->  phone
@MainActor
final class StreamController: ObservableObject {
    @Published var statusText = "Stopped"
    @Published var isStreaming = false
    @Published var localAddresses: [String] = []
    @Published var hasTouchPermission = TouchInputInjector.hasAccessibilityPermission(askUser: false)

    let serverPort: UInt16 = 50505
    private let framesPerSecond = 30
    private let bitRate = 8_000_000 // 8 Mbit/s

    // Phone screen in landscape (Galaxy A06). The video is sent at exactly this size.
    // TODO (touch step): the phone will send its real size when it connects.
    private let phoneScreenSize = ScreenCapturer.CaptureSize(width: 1600, height: 720)
    // The virtual display "looks like" this many points (Retina: twice the pixels).
    // Smaller numbers = bigger text on the phone, but less room for windows.
    let virtualDisplayPointWidth = 1200
    let virtualDisplayPointHeight = 540

    private var virtualDisplayManager: VirtualDisplayManager?
    private var screenCapturer: ScreenCapturer?
    private var videoEncoder: VideoEncoder?
    private var networkServer: NetworkServer?

    func refreshTouchPermission() {
        hasTouchPermission = TouchInputInjector.hasAccessibilityPermission(askUser: false)
    }

    func refreshLocalAddresses() {
        localAddresses = LocalNetworkAddresses.currentIPv4Addresses()
    }

    func startStreaming() async {
        guard !isStreaming else { return }
        // Set right away so a second click on Start during startup does nothing.
        isStreaming = true
        statusText = "Starting..."

        do {
            // Each part is stored as soon as it exists, so stopStreaming() can clean it up
            // if a later step fails (otherwise the port or the virtual display would leak).
            let displayManager = VirtualDisplayManager()
            virtualDisplayManager = displayManager
            let virtualDisplayID = try await displayManager.createDisplay(
                name: "Second Screen (Android)",
                pointWidth: virtualDisplayPointWidth,
                pointHeight: virtualDisplayPointHeight
            )

            // Without this permission macOS silently ignores the touch clicks.
            hasTouchPermission = TouchInputInjector.hasAccessibilityPermission(askUser: true)
            let touchInputInjector = TouchInputInjector(displayID: virtualDisplayID)

            let capturer = ScreenCapturer()
            screenCapturer = capturer
            let captureSize = try await capturer.prepare(displayID: virtualDisplayID, outputSize: phoneScreenSize,
                                                         framesPerSecond: framesPerSecond)
            let encoder = try VideoEncoder(width: captureSize.width, height: captureSize.height,
                                           framesPerSecond: framesPerSecond, bitRate: bitRate)
            videoEncoder = encoder
            let server = NetworkServer(port: serverPort)
            networkServer = server

            let updateStatus: @Sendable (String) -> Void = { [weak self] text in
                Task { @MainActor in self?.statusText = text }
            }
            let handleServerFailure: @Sendable (String) -> Void = { [weak self] text in
                Task { @MainActor in
                    await self?.stopStreaming()
                    self?.statusText = text
                }
            }
            Self.connectPipeline(capturer: capturer, encoder: encoder, server: server,
                                 touchInputInjector: touchInputInjector,
                                 captureSize: captureSize, updateStatus: updateStatus,
                                 handleServerFailure: handleServerFailure)

            try server.start()
            try await capturer.startCapture()
            refreshLocalAddresses()
        } catch {
            await stopStreaming()
            statusText = "Error: \(error.localizedDescription)"
        }
    }

    func stopStreaming() async {
        // Order matters: stop reading the display before it is destroyed.
        await screenCapturer?.stop()
        videoEncoder?.stop()
        networkServer?.stop()
        virtualDisplayManager?.destroyDisplay()
        screenCapturer = nil
        videoEncoder = nil
        networkServer = nil
        virtualDisplayManager = nil
        isStreaming = false
        statusText = "Stopped"
    }

    /// "nonisolated" on purpose: these closures run on background queues
    /// (capture queue, encoder queue, network queue), never on the main thread.
    private nonisolated static func connectPipeline(
        capturer: ScreenCapturer,
        encoder: VideoEncoder,
        server: NetworkServer,
        touchInputInjector: TouchInputInjector,
        captureSize: ScreenCapturer.CaptureSize,
        updateStatus: @escaping @Sendable (String) -> Void,
        handleServerFailure: @escaping @Sendable (String) -> Void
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
        server.onServerFailed = handleServerFailure

        // 4. Touches from the phone become mouse clicks on the virtual display.
        server.onMessageReceived = { messageType, payload in
            guard messageType == ClientMessageType.touchEvent.rawValue,
                  let touchEvent = TouchEvent(payload: payload) else { return }
            touchInputInjector.handle(touchEvent)
        }
    }
}
