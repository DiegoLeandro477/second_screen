import Foundation
import CoreMedia
import VideoToolbox

enum VideoEncoderError: LocalizedError {
    case sessionCreationFailed(OSStatus)

    var errorDescription: String? {
        switch self {
        case .sessionCreationFailed(let status):
            return "Could not create the H.264 encoder (status \(status))."
        }
    }
}

/// Compresses screen images into H.264 using the Mac's hardware encoder (VideoToolbox).
final class VideoEncoder {
    struct EncodedFrame {
        /// Frame data in Annex-B format (each NAL unit starts with 00 00 00 01).
        let annexBData: Data
        let isKeyFrame: Bool
        /// Only present on key frames.
        let sequenceParameterSet: Data?
        /// Only present on key frames.
        let pictureParameterSet: Data?
    }

    var onEncodedFrame: ((EncodedFrame) -> Void)?

    private var compressionSession: VTCompressionSession?
    private let keyFrameRequestLock = NSLock()
    private var isKeyFrameRequested = true

    private static let annexBStartCode: [UInt8] = [0, 0, 0, 1]

    init(width: Int, height: Int, framesPerSecond: Int, bitRate: Int) throws {
        // Low-latency mode: the encoder sends each frame as soon as it is ready.
        let encoderSpecification: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]

        var newSession: VTCompressionSession?
        let creationStatus = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpecification as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil, // We use the closure version of EncodeFrame instead.
            refcon: nil,
            compressionSessionOut: &newSession
        )
        guard creationStatus == noErr, let session = newSession else {
            throw VideoEncoderError.sessionCreationFailed(creationStatus)
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel,
                             value: kVTProfileLevel_H264_ConstrainedBaseline_AutoLevel)
        // No B-frames: frames leave the encoder in the same order they enter.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitRate as CFNumber)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: framesPerSecond as CFNumber)
        // A key frame at least every 2 seconds, so the phone can recover from errors.
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
                             value: (framesPerSecond * 2) as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(session)

        compressionSession = session
    }

    /// The next encoded frame will be a key frame (used when a phone connects).
    func requestKeyFrame() {
        keyFrameRequestLock.lock()
        isKeyFrameRequested = true
        keyFrameRequestLock.unlock()
    }

    func encode(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        guard let session = compressionSession else { return }

        var frameProperties: CFDictionary?
        keyFrameRequestLock.lock()
        if isKeyFrameRequested {
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            isKeyFrameRequested = false
        }
        keyFrameRequestLock.unlock()

        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: .invalid,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            self.handleEncodedSampleBuffer(sampleBuffer)
        }
    }

    func stop() {
        if let session = compressionSession {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        compressionSession = nil
    }

    // MARK: - Private helpers

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        let isKeyFrame = Self.isKeyFrame(sampleBuffer)

        var sequenceParameterSet: Data?
        var pictureParameterSet: Data?
        if isKeyFrame, let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) {
            sequenceParameterSet = Self.parameterSet(from: formatDescription, at: 0)
            pictureParameterSet = Self.parameterSet(from: formatDescription, at: 1)
        }

        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let totalLength = CMBlockBufferGetDataLength(dataBuffer)
        var avccData = Data(count: totalLength)
        let copyStatus = avccData.withUnsafeMutableBytes { rawBuffer in
            CMBlockBufferCopyDataBytes(dataBuffer, atOffset: 0, dataLength: totalLength,
                                       destination: rawBuffer.baseAddress!)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return }

        let encodedFrame = EncodedFrame(
            annexBData: Self.convertAvccToAnnexB(avccData),
            isKeyFrame: isKeyFrame,
            sequenceParameterSet: sequenceParameterSet,
            pictureParameterSet: pictureParameterSet
        )
        onEncodedFrame?(encodedFrame)
    }

    private static func isKeyFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[CFString: Any]],
              let firstAttachments = attachmentsArray.first else {
            return true
        }
        let isNotSyncFrame = firstAttachments[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        return !isNotSyncFrame
    }

    private static func parameterSet(from formatDescription: CMFormatDescription, at index: Int) -> Data? {
        var parameterSetPointer: UnsafePointer<UInt8>?
        var parameterSetSize = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: index,
            parameterSetPointerOut: &parameterSetPointer,
            parameterSetSizeOut: &parameterSetSize,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        )
        guard status == noErr, let parameterSetPointer else { return nil }
        return Data(bytes: parameterSetPointer, count: parameterSetSize)
    }

    /// VideoToolbox gives "AVCC" data: each NAL unit starts with its 4-byte length.
    /// Android's decoder wants "Annex-B": each NAL unit starts with 00 00 00 01.
    private static func convertAvccToAnnexB(_ avccData: Data) -> Data {
        let avccBytes = [UInt8](avccData)
        var annexBData = Data(capacity: avccBytes.count)
        var readOffset = 0

        while readOffset + 4 <= avccBytes.count {
            let nalUnitLength = Int(avccBytes[readOffset]) << 24
                | Int(avccBytes[readOffset + 1]) << 16
                | Int(avccBytes[readOffset + 2]) << 8
                | Int(avccBytes[readOffset + 3])
            readOffset += 4
            guard nalUnitLength > 0, readOffset + nalUnitLength <= avccBytes.count else { break }

            annexBData.append(contentsOf: annexBStartCode)
            annexBData.append(contentsOf: avccBytes[readOffset ..< readOffset + nalUnitLength])
            readOffset += nalUnitLength
        }
        return annexBData
    }
}
