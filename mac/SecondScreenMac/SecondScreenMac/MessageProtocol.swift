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

// MARK: - Phone → Mac

/// Messages sent from the phone to the Mac. Same layout: [type][length][payload].
/// Numbers start at 20 so they are never confused with Mac → phone messages.
enum ClientMessageType: UInt8 {
    /// Payload (9 bytes): action UInt8 (0 down, 1 move, 2 up)
    /// + x Float32 + y Float32, big-endian, from 0 to 1 relative to the video.
    case touchEvent = 20
}

/// One finger event from the phone. Coordinates are relative (0...1),
/// so the phone does not need to know the Mac display resolution.
struct TouchEvent {
    enum Action: UInt8 {
        case down = 0
        case move = 1
        case up = 2
    }

    let action: Action
    let normalizedX: Double
    let normalizedY: Double

    init?(payload: Data) {
        let bytes = [UInt8](payload)
        guard bytes.count == 9, let action = Action(rawValue: bytes[0]) else { return nil }
        self.action = action
        normalizedX = Double(Self.readBigEndianFloat(bytes, offset: 1))
        normalizedY = Double(Self.readBigEndianFloat(bytes, offset: 5))
    }

    private static func readBigEndianFloat(_ bytes: [UInt8], offset: Int) -> Float {
        let bitPattern = UInt32(bytes[offset]) << 24
            | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8
            | UInt32(bytes[offset + 3])
        return Float(bitPattern: bitPattern)
    }
}
