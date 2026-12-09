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
    /// The image is scaled to outputSize (the phone screen), so the phone never
    /// receives more pixels than it can show and its decoder stays within limits.
    func prepare(displayID: CGDirectDisplayID, outputSize: CaptureSize, framesPerSecond: Int) async throws -> CaptureSize {
        let selectedDisplay = try await findDisplay(displayID: displayID)

        // H.264 needs even width and height. "& ~1" removes 1 if the number is odd.
        let captureSize = CaptureSize(width: outputSize.width & ~1, height: outputSize.height & ~1)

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

    /// A display that was just created (our virtual one) takes a moment to appear
    /// in ScreenCaptureKit, so keep looking for up to 3 seconds.
    private func findDisplay(displayID: CGDirectDisplayID) async throws -> SCDisplay {
        for _ in 0..<30 {
            let shareableContent = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            if let display = shareableContent.displays.first(where: { $0.displayID == displayID }) {
                return display
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw ScreenCapturerError.noDisplayFound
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
