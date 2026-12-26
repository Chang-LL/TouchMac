import Foundation
import CoreGraphics
import ApplicationServices
import AppKit

public final class InputInjector: @unchecked Sendable {
    /// Magic user-data tag stamped on every remotely injected CGEvent ("TMAC").
    /// TouchMac's local NSEvent monitor inspects this tag and drops any remote event targeting TouchMac's own UI.
    public static let remoteEventMagicTag: Int64 = 0x544D_4143

    private let queue = DispatchQueue(label: "com.touchmac.input", qos: .userInteractive)
    private let selfPID = ProcessInfo.processInfo.processIdentifier
    private var isLeftButtonDown = false
    private var lastClickPoint: CGPoint = .zero
    private var lastClickTime: TimeInterval = 0
    private var clickCount: Int64 = 1
    private var pressedKeyCodes: Set<UInt16> = []

    public init() {}

    public static func isRemoteInjectedEvent(_ cgEvent: CGEvent?) -> Bool {
        guard let cgEvent else { return false }
        return cgEvent.getIntegerValueField(.eventSourceUserData) == remoteEventMagicTag
    }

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
            // Security guard: never allow remote pointer clicks/drags onto TouchMac's own approval or control windows.
            if self.isPointTargetingSelfProcess(point) {
                if self.isLeftButtonDown && action == "up" {
                    self.isLeftButtonDown = false
                }
                return
            }

            switch action {
            case "move":
                self.postMouse(type: self.isLeftButtonDown ? .leftMouseDragged : .mouseMoved, point: point, button: .left)

            case "click":
                // Crisp atomic single-tap click; only increments clickState on rapid intentional double-taps (<260ms, <10px).
                let now = Date().timeIntervalSinceReferenceDate
                let dist = hypot(point.x - self.lastClickPoint.x, point.y - self.lastClickPoint.y)
                if now - self.lastClickTime < 0.26 && dist < 10 {
                    self.clickCount = min(self.clickCount + 1, 3)
                } else {
                    self.clickCount = 1
                }
                self.lastClickTime = now
                self.lastClickPoint = point
                self.isLeftButtonDown = false
                self.postMouse(type: .mouseMoved, point: point, button: .left)
                self.postMouse(type: .leftMouseDown, point: point, button: .left, clickState: self.clickCount)
                self.postMouse(type: .leftMouseUp, point: point, button: .left, clickState: self.clickCount)

            case "down":
                let now = Date().timeIntervalSinceReferenceDate
                let dist = hypot(point.x - self.lastClickPoint.x, point.y - self.lastClickPoint.y)
                if now - self.lastClickTime < 0.26 && dist < 10 {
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
            guard let self, !self.isPointTargetingSelfProcess(point) else { return }
            self.postMouse(type: .mouseMoved, point: point, button: .left)
            guard let event = CGEvent(
                scrollWheelEvent2Source: nil,
                units: .pixel,
                wheelCount: 2,
                wheel1: Int32(dy.rounded()),
                wheel2: Int32(dx.rounded()),
                wheel3: 0
            ) else { return }
            event.location = point
            event.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
            event.post(tap: .cghidEventTap)
        }
    }

    public static func cgEventFlags(from flagNames: [String]?) -> CGEventFlags {
        guard let flagNames else { return [] }
        var result: CGEventFlags = []
        for name in flagNames {
            switch name.lowercased() {
            case "cmd", "command", "meta": result.insert(.maskCommand)
            case "ctrl", "control": result.insert(.maskControl)
            case "opt", "option", "alt": result.insert(.maskAlternate)
            case "shift": result.insert(.maskShift)
            default: break
            }
        }
        return result
    }

    public func handleKey(action: String, keyCode: UInt16, flags: [String]? = nil) {
        let eventFlags = Self.cgEventFlags(from: flags)
        queue.async { [weak self] in
            guard let self else { return }
            // Security guard: never allow remote keyboard input while TouchMac's own UI is frontmost.
            if self.isSelfProcessFrontmost() {
                return
            }
            switch action {
            case "down":
                self.pressedKeyCodes.insert(keyCode)
                if let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true) {
                    if !eventFlags.isEmpty { e.flags = eventFlags }
                    e.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    e.post(tap: .cghidEventTap)
                }
            case "up":
                self.pressedKeyCodes.remove(keyCode)
                if let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false) {
                    if !eventFlags.isEmpty { e.flags = eventFlags }
                    e.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    e.post(tap: .cghidEventTap)
                }
            case "tap":
                if let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: true),
                   let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false) {
                    if !eventFlags.isEmpty {
                        down.flags = eventFlags
                        up.flags = eventFlags
                    }
                    down.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    up.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
            default:
                break
            }
        }
    }

    /// Injects arbitrary Unicode text (Chinese, English, symbols, emoji) directly via CGEvent,
    /// independent of the Mac's currently active input method.
    public func handleText(_ text: String) {
        guard !text.isEmpty else { return }
        let utf16 = Array(text.utf16)
        queue.async { [weak self] in
            guard let self, !self.isSelfProcessFrontmost() else { return }
            let chunkSize = 16
            var idx = 0
            while idx < utf16.count {
                let end = min(idx + chunkSize, utf16.count)
                var slice = Array(utf16[idx..<end])
                if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                   let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                    slice.withUnsafeMutableBufferPointer { buf in
                        guard let base = buf.baseAddress else { return }
                        down.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                        up.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: base)
                    }
                    down.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    up.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    down.post(tap: .cghidEventTap)
                    up.post(tap: .cghidEventTap)
                }
                idx = end
            }
        }
    }

    /// Releases any held keys to prevent stuck keys if the iPad client loses focus or disconnects.
    public func releaseAllKeys() {
        queue.async { [weak self] in
            guard let self else { return }
            for keyCode in self.pressedKeyCodes {
                if let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: false) {
                    up.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
                    up.post(tap: .cghidEventTap)
                }
            }
            self.pressedKeyCodes.removeAll()
        }
    }

    private func isSelfProcessFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == selfPID
    }

    /// Returns true if the topmost visible on-screen window under `point` belongs to TouchMac itself
    /// (including the floating approval panel, menu bar popover, and menu bar status icon).
    private func isPointTargetingSelfProcess(_ point: CGPoint) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        for info in list {
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict),
                  rect.contains(point) else {
                continue
            }
            let ownerPID = (info[kCGWindowOwnerPID as String] as? Int32) ?? 0
            return ownerPID == selfPID
        }
        return false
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
        event.setIntegerValueField(.eventSourceUserData, value: Self.remoteEventMagicTag)
        event.post(tap: .cghidEventTap)
    }
}
