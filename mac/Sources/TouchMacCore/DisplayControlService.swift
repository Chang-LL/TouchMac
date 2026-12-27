import Foundation
import CoreGraphics
import Darwin

/// Controls Apple Silicon / built-in Mac display brightness and immediate screen locking via
/// runtime-loaded macOS system frameworks (`DisplayServices` and `login.framework`).
/// Uses `dlopen`/`dlsym` so it degrades gracefully without crashing if symbols change on future macOS versions.
public final class DisplayControlService: @unchecked Sendable {
    private typealias GetBrightnessFunc = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightnessFunc = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias LockScreenFunc = @convention(c) () -> Void

    private let lock = NSLock()
    private var displayServicesHandle: UnsafeMutableRawPointer?
    private var loginFrameworkHandle: UnsafeMutableRawPointer?
    private var getBrightnessImpl: GetBrightnessFunc?
    private var setBrightnessImpl: SetBrightnessFunc?
    private var lockScreenImpl: LockScreenFunc?

    private var savedBrightness: [CGDirectDisplayID: Float] = [:]

    public init() {
        loadDisplayServices()
        loadLoginFramework()
    }

    deinit {
        restoreBrightnessIfNeeded()
        if let handle = displayServicesHandle {
            dlclose(handle)
        }
        if let handle = loginFrameworkHandle {
            dlclose(handle)
        }
    }

    public var isScreenDimmedByUs: Bool {
        lock.withLock { !savedBrightness.isEmpty }
    }

    /// Saves current brightness of built-in/Apple displays and sets backlight brightness to 0.0 (black screen)
    /// without triggering macOS Lock Screen.
    public func dimDisplaysIfNeeded() {
        lock.withLock {
            guard savedBrightness.isEmpty else { return }
            guard let getFn = getBrightnessImpl, let setFn = setBrightnessImpl else { return }

            for displayID in controllableDisplayIDs() {
                var current: Float = 0
                if getFn(displayID, &current) == 0 {
                    // Only save & dim displays that are currently lit
                    if current > 0.01 {
                        if setFn(displayID, 0.0) == 0 {
                            savedBrightness[displayID] = current
                        }
                    }
                }
            }
        }
    }

    /// Restores every display previously dimmed by TouchMac back to its original brightness.
    public func restoreBrightnessIfNeeded() {
        lock.withLock {
            guard !savedBrightness.isEmpty, let setFn = setBrightnessImpl else {
                savedBrightness.removeAll()
                return
            }
            for (displayID, original) in savedBrightness {
                let target = max(0.05, min(1.0, original))
                _ = setFn(displayID, target)
            }
            savedBrightness.removeAll()
        }
    }

    /// Locks macOS immediately (equivalent to Control + Command + Q).
    @discardableResult
    public func lockScreenImmediately() -> Bool {
        guard let lockFn = lockScreenImpl else { return false }
        lockFn()
        return true
    }

    // MARK: - Private

    private func loadDisplayServices() {
        let path = "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        displayServicesHandle = handle
        if let getSym = dlsym(handle, "DisplayServicesGetBrightness") {
            getBrightnessImpl = unsafeBitCast(getSym, to: GetBrightnessFunc.self)
        }
        if let setSym = dlsym(handle, "DisplayServicesSetBrightness") {
            setBrightnessImpl = unsafeBitCast(setSym, to: SetBrightnessFunc.self)
        }
    }

    private func loadLoginFramework() {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let handle = dlopen(path, RTLD_LAZY) else { return }
        loginFrameworkHandle = handle
        if let lockSym = dlsym(handle, "SACLockScreenImmediate") {
            lockScreenImpl = unsafeBitCast(lockSym, to: LockScreenFunc.self)
        }
    }

    private func controllableDisplayIDs() -> [CGDirectDisplayID] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
            return [CGMainDisplayID()]
        }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else {
            return [CGMainDisplayID()]
        }
        return Array(displays.prefix(Int(count)))
    }
}
