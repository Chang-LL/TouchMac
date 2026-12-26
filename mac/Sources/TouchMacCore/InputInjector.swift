import Foundation
import CoreGraphics
import ApplicationServices

public final class InputInjector: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.touchmac.input", qos: .userInteractive)
    private var isLeftButtonDown = false
    private var lastClickPoint: CGPoint = .zero
    private var lastClickTime: TimeInterval = 0
    private var clickCount: Int64 = 1

    public init() {}

    public static func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    public static func requestAccessibilityPermission() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Maps normalized [0, 1] coordinates into the target source's Quartz global screen coordinates.
    public static func mapNormalizedPoint(x: Double, y: Double, in frame: CGRect) -> CGPoint {
        let clampedX = min(max(x, 0.0), 1.0)
        let clampedY = min(max(y, 0.0), 1.0)
        return CGPoint(
            x: frame.origin.x + clampedX * frame.size.width,
            y: frame.origin.y + clampedY * frame.size.height
        )
    }

    public func handleMouse(action: String, nx: Double, ny: Double, sourceFrame: CGRect) {
        let point = Self.mapNormalizedPoint(x: nx, y: ny, in: sourceFrame)
        queue.async { [weak self] in
            guard let self else { return }
            switch action {
            case "move":
                self.postMouse(type: self.isLeftButtonDown ? .leftMouseDragged : .mouseMoved, point: point, button: .left)

            case "down":
                let now = Date().timeIntervalSinceReferenceDate
                let dist = hypot(point.x - self.lastClickPoint.x, point.y - self.lastClickPoint.y)
                if now - self.lastClickTime < 0.35 && dist < 18 {
                    self.clickCount = min(self.clickCount + 1, 3)
                } else {
                    self.clickCount = 1
                }
                self.lastClickTime = now
                self.lastClickPoint = point
                self.isLeftButtonDown = true
                // Move first so games (e.g. Slay the Spire) register hover/target before left-down
                self.postMouse(type: .mouseMoved, point: point, button: .left)
                self.postMouse(type: .leftMouseDown, point: point, button: .left, clickState: self.clickCount)

            case "drag":
                self.isLeftButtonDown = true
                self.postMouse(type: .leftMouseDragged, point: point, button: .left)

            case "up":
                self.isLeftButtonDown = false
                self.postMouse(type: .leftMouseUp, point: point, button: .left, clickState: self.clickCount)

            case "rightClick":
                self.postMouse(type: .mouseMoved, point: point, button: .right)
                self.postMouse(type: .rightMouseDown, point: point, button: .right, clickState: 1)
                self.postMouse(type: .rightMouseUp, point: point, button: .right, clickState: 1)

            case "doubleClick":
                self.postMouse(type: .mouseMoved, point: point, button: .left)
                self.postMouse(type: .leftMouseDown, point: point, button: .left, clickState: 1)
                self.postMouse(type: .leftMouseUp, point: point, button: .left, clickState: 1)
                self.postMouse(type: .leftMouseDown, point: point, button: .left, clickState: 2)
                self.postMouse(type: .leftMouseUp, point: point, button: .left, clickState: 2)

            default:
                break
            }
        }
    }

    public func handleScroll(nx: Double, ny: Double, dx: Double, dy: Double, sourceFrame: CGRect) {
        let point = Self.mapNormalizedPoint(x: nx, y: ny, in: sourceFrame)
        queue.async { [weak self] in
            self?.postMouse(type: .mouseMoved, point: point, button: .left)
            guard let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(dy.rounded()),
                wheel2: Int32(dx.rounded()),
                wheel3: 0
            ) else { return }
            event.location = point
            event.post(tap: .cghidEventTap)
        }
    }

    public func handleKey(action: String, keyCode: UInt16) {
        queue.async {
            switch action {
            case "down":
                if let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true) {
                    e.post(tap: .cghidEventTap)
                }
            case "up":
                if let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false) {
                    e.post(tap: .cghidEventTap)
                }
            case "tap":
                if let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true),
                   let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false) {
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
            default:
                break
            }
        }
    }

    private func postMouse(type: CGEventType, point: CGPoint, button: CGMouseButton, clickState: Int64? = nil) {
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: button
        ) else { return }
        if let clickState {
            event.setIntegerValueField(.mouseEventClickState, value: clickState)
        }
        event.post(tap: .cghidEventTap)
    }
}
