import Foundation
import CoreGraphics
import ApplicationServices

/// Turns finger touches from the phone into mouse events on the virtual display:
/// touch = click, drag = mouse drag, two quick taps = double click.
/// macOS only accepts these events if the app has the Accessibility permission.
final class TouchInputInjector {
    private let displayID: CGDirectDisplayID

    // Only touched on the network queue (one touch event at a time).
    private var isFingerDown = false
    private var lastPressTime: TimeInterval = 0
    private var lastPressLocation = CGPoint.zero
    private var clickCount = 1

    private let doubleClickMaximumInterval: TimeInterval = 0.4
    private let doubleClickMaximumDistance: CGFloat = 20 // points

    init(displayID: CGDirectDisplayID) {
        self.displayID = displayID
    }

    /// askUser = true shows the macOS dialog that leads to System Settings → Accessibility.
    static func hasAccessibilityPermission(askUser: Bool) -> Bool {
        // Literal key instead of kAXTrustedCheckOptionPrompt (a global var, not concurrency-safe).
        let options = ["AXTrustedCheckOptionPrompt": askUser] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func handle(_ touchEvent: TouchEvent) {
        let location = globalLocation(normalizedX: touchEvent.normalizedX, normalizedY: touchEvent.normalizedY)

        switch touchEvent.action {
        case .down:
            updateClickCount(pressLocation: location)
            isFingerDown = true
            postMouseEvent(type: .leftMouseDown, at: location)
        case .move:
            guard isFingerDown else { return }
            postMouseEvent(type: .leftMouseDragged, at: location)
        case .up:
            guard isFingerDown else { return }
            isFingerDown = false
            postMouseEvent(type: .leftMouseUp, at: location)
        }
    }

    /// The phone sends 0...1; macOS wants points in the global desktop space,
    /// where the virtual display sits somewhere next to the main display.
    private func globalLocation(normalizedX: Double, normalizedY: Double) -> CGPoint {
        let displayBounds = CGDisplayBounds(displayID)
        let clampedX = min(max(normalizedX, 0), 1)
        let clampedY = min(max(normalizedY, 0), 1)
        // "- 1" keeps the last row/column inside the display instead of on the next one.
        return CGPoint(
            x: displayBounds.minX + min(clampedX * displayBounds.width, displayBounds.width - 1),
            y: displayBounds.minY + min(clampedY * displayBounds.height, displayBounds.height - 1)
        )
    }

    /// macOS only sees a double click if the second press says "click number 2".
    private func updateClickCount(pressLocation: CGPoint) {
        let now = ProcessInfo.processInfo.systemUptime
        let distance = hypot(pressLocation.x - lastPressLocation.x, pressLocation.y - lastPressLocation.y)
        let isQuickRepeat = now - lastPressTime < doubleClickMaximumInterval && distance < doubleClickMaximumDistance
        clickCount = isQuickRepeat ? clickCount + 1 : 1
        lastPressTime = now
        lastPressLocation = pressLocation
    }

    private func postMouseEvent(type: CGEventType, at location: CGPoint) {
        guard let mouseEvent = CGEvent(mouseEventSource: nil, mouseType: type,
                                       mouseCursorPosition: location, mouseButton: .left) else { return }
        mouseEvent.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        mouseEvent.post(tap: .cghidEventTap)
    }
}
