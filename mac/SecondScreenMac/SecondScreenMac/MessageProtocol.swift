import Foundation

/// Every message sent from the Mac to the phone has this layout:
///
///     [1 byte: message type][4 bytes: payload length, big-endian][payload bytes]
///
/// The Android app (ScreenStreamClient.kt) must use the same numbers.
enum MessageType: UInt8 {
    /// Payload: width (UInt32) + height (UInt32), both big-endian.
    case videoSize = 1
    /// Payload: H.264 SPS NAL unit, without start code.
    case sequenceParameterSet = 2
    /// Payload: H.264 PPS NAL unit, without start code.
    case pictureParameterSet = 3
    /// Payload: one encoded frame in Annex-B format (depends on previous frames).
    case videoDeltaFrame = 4
    /// Payload: one encoded frame in Annex-B format (can be decoded alone).
    case videoKeyFrame = 5
}

enum MessageBuilder {
    static func buildMessage(type: MessageType, payload: Data) -> Data {
        var message = Data(capacity: 5 + payload.count)
        message.append(type.rawValue)
        appendBigEndian(UInt32(payload.count), to: &message)
        message.append(payload)
        return message
    }

    static func buildVideoSizeMessage(width: Int, height: Int) -> Data {
        var payload = Data()
        appendBigEndian(UInt32(width), to: &payload)
        appendBigEndian(UInt32(height), to: &payload)
        return buildMessage(type: .videoSize, payload: payload)
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        var bigEndianValue = value.bigEndian
        withUnsafeBytes(of: &bigEndianValue) { data.append(contentsOf: $0) }
    }
}
