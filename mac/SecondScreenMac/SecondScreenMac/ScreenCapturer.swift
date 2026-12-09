import Foundation
import CoreMedia
import ScreenCaptureKit

enum ScreenCapturerError: LocalizedError {
    case noDisplayFound
    case notPrepared

    var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return "No display found. Check the Screen Recording permission."
        case .notPrepared:
            return "Call prepare() before startCapture()."
        }
    }
}

/// Captures a display with ScreenCaptureKit and delivers each new image.
final class ScreenCapturer: NSObject, SCStreamOutput, SCStreamDelegate {
    struct CaptureSize {
        let width: Int
        let height: Int
    }

    var onPixelBuffer: ((CVPixelBuffer, CMTime) -> Void)?
    var onStopped: ((Error) -> Void)?

    private var stream: SCStream?
    private let sampleQueue = DispatchQueue(label: "second.screen.capture.samples")

    /// Finds the display and configures the capture. Returns the video size.
    /// Step 1 (MVP): captures the MAIN display (mirroring).
    /// Step 3: this is where we will pick the VIRTUAL display instead.
    func prepare(framesPerSecond: Int) async throws -> CaptureSize {
        let shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let selectedDisplay = shareableContent.displays.first else {
            throw ScreenCapturerError.noDisplayFound
        }

        // H.264 needs even width and height. "& ~1" removes 1 if the number is odd.
        let captureSize = CaptureSize(width: selectedDisplay.width & ~1, height: selectedDisplay.height & ~1)

        let contentFilter = SCContentFilter(display: selectedDisplay, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.width = captureSize.width
        configuration.height = captureSize.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(framesPerSecond))
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange // Best format for the encoder.
        configuration.showsCursor = true
        configuration.queueDepth = 5

        let newStream = SCStream(filter: contentFilter, configuration: configuration, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
        stream = newStream
        return captureSize
    }

    func startCapture() async throws {
        guard let stream else { throw ScreenCapturerError.notPrepared }
        try await stream.startCapture()
    }

    func stop() async {
        try? await stream?.stopCapture()
        stream = nil
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }

        // ScreenCaptureKit only sends "complete" frames when something changed on screen.
        // "Idle" frames have no new pixels, so we skip them.
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let frameStatusRawValue = attachmentsArray.first?[.status] as? Int,
              let frameStatus = SCFrameStatus(rawValue: frameStatusRawValue),
              frameStatus == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }

        onPixelBuffer?(pixelBuffer, CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStopped?(error)
    }
}
