import Foundation
import CoreGraphics

enum VirtualDisplayError: LocalizedError {
    case creationFailed
    case settingsRejected
    case retinaModeNotFound(pointWidth: Int, pointHeight: Int)

    var errorDescription: String? {
        switch self {
        case .creationFailed:
            return "macOS refused to create the virtual display."
        case .settingsRejected:
            return "macOS rejected the virtual display modes."
        case .retinaModeNotFound(let pointWidth, let pointHeight):
            return "Retina mode \(pointWidth)x\(pointHeight) not found on the virtual display."
        }
    }
}

/// Creates a fake monitor with Apple's private CGVirtualDisplay API.
/// macOS treats it like a real external display: windows can be dragged onto it
/// and it shows up in System Settings → Displays. It disappears when this object is released.
final class VirtualDisplayManager {
    private(set) var displayID: CGDirectDisplayID = kCGNullDirectDisplay

    // Must stay alive: releasing it removes the display from macOS.
    private var virtualDisplay: CGVirtualDisplay?

    /// Creates the display in Retina (2x) mode: it "looks like" pointWidth x pointHeight,
    /// with twice as many real pixels, so text stays sharp and readable on the phone.
    func createDisplay(name: String, pointWidth: Int, pointHeight: Int) async throws -> CGDirectDisplayID {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.setDispatchQueue(DispatchQueue.main)
        descriptor.name = name
        descriptor.maxPixelsWide = UInt32(pointWidth * 2)
        descriptor.maxPixelsHigh = UInt32(pointHeight * 2)
        // Only used by macOS to guess the physical size (about a phone screen).
        descriptor.sizeInMillimeters = CGSize(width: 150, height: 150.0 * Double(pointHeight) / Double(pointWidth))
        descriptor.vendorID = 0x5353 // "SS": any fixed numbers, so macOS remembers the arrangement.
        descriptor.productID = 0x0001
        descriptor.serialNum = 0x0001

        guard let newDisplay = CGVirtualDisplay(descriptor: descriptor) else {
            throw VirtualDisplayError.creationFailed
        }

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 1
        settings.modes = [CGVirtualDisplayMode(width: UInt(pointWidth), height: UInt(pointHeight), refreshRate: 60)]
        guard newDisplay.apply(settings) else {
            throw VirtualDisplayError.settingsRejected
        }

        virtualDisplay = newDisplay
        displayID = newDisplay.displayID

        // macOS picks a non-Retina mode by default (tiny text), so select the Retina one.
        try await selectRetinaMode(pointWidth: pointWidth, pointHeight: pointHeight)
        return displayID
    }

    func destroyDisplay() {
        virtualDisplay = nil
        displayID = kCGNullDirectDisplay
    }

    private func selectRetinaMode(pointWidth: Int, pointHeight: Int) async throws {
        // The new display's modes take a moment to appear, so try for up to 2 seconds.
        for _ in 0..<20 {
            if let retinaMode = findRetinaMode(pointWidth: pointWidth, pointHeight: pointHeight) {
                var configuration: CGDisplayConfigRef?
                CGBeginDisplayConfiguration(&configuration)
                CGConfigureDisplayWithDisplayMode(configuration, displayID, retinaMode, nil)
                CGCompleteDisplayConfiguration(configuration, .forSession)
                return
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw VirtualDisplayError.retinaModeNotFound(pointWidth: pointWidth, pointHeight: pointHeight)
    }

    private func findRetinaMode(pointWidth: Int, pointHeight: Int) -> CGDisplayMode? {
        // Without this option macOS hides the Retina duplicates of each size.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let allModes = (CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode]) ?? []
        return allModes.first { mode in
            mode.width == pointWidth && mode.height == pointHeight && mode.pixelWidth == pointWidth * 2
        }
    }
}
