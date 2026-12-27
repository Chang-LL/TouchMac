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
    private var lastObservedBrightness: [CGDirectDisplayID: Float] = [:]
    private var manualBrightenedAt: [CGDirectDisplayID: Date] = [:]
    private var redimMonitorTimer: DispatchSourceTimer?
    private var autoRedimDelaySeconds: Int = 60
    private var isDimmingSessionActive = false
    private let monitorQueue = DispatchQueue(label: "com.touchmac.display.monitor", qos: .utility)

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
    /// If `autoRedimDelaySeconds > 0`, also monitors for manual F2 brighten actions and automatically
    /// re-dims the screen after that many seconds.
    public func dimDisplaysIfNeeded(autoRedimDelaySeconds: Int = 60) {
        lock.withLock {
            self.autoRedimDelaySeconds = max(0, autoRedimDelaySeconds)
            self.isDimmingSessionActive = true

            if savedBrightness.isEmpty, let getFn = getBrightnessImpl, let setFn = setBrightnessImpl {
                for displayID in controllableDisplayIDs() {
                    var current: Float = 0
                    if getFn(displayID, &current) == 0 {
                        if current > 0.01 {
                            if setFn(displayID, 0.0) == 0 {
                                savedBrightness[displayID] = current
                                lastObservedBrightness[displayID] = 0.0
                            }
                        } else {
                            // Even if already at 0, remember a safe fallback brightness (0.5) if user restores later
                            lastObservedBrightness[displayID] = current
                        }
                    }
                }
            }

            if self.autoRedimDelaySeconds > 0 {
                startMonitorLocked()
            } else {
                stopMonitorLocked()
            }
        }
    }

    /// Restores every display previously dimmed by TouchMac back to its original brightness.
    public func restoreBrightnessIfNeeded() {
        lock.withLock {
            isDimmingSessionActive = false
            stopMonitorLocked()
            manualBrightenedAt.removeAll()
            lastObservedBrightness.removeAll()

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

    private func startMonitorLocked() {
        guard redimMonitorTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: monitorQueue)
        timer.schedule(deadline: .now() + 2.0, repeating: 2.0, leeway: .milliseconds(300))
        timer.setEventHandler { [weak self] in
            self?.checkForManualBrightenAndRedim()
        }
        redimMonitorTimer = timer
        timer.resume()
    }

    private func stopMonitorLocked() {
        redimMonitorTimer?.cancel()
        redimMonitorTimer = nil
    }

    private func checkForManualBrightenAndRedim() {
        lock.withLock {
            guard isDimmingSessionActive, autoRedimDelaySeconds > 0 else { return }
            guard let getFn = getBrightnessImpl, let setFn = setBrightnessImpl else { return }

            let now = Date()
            let displayIDs = savedBrightness.isEmpty ? controllableDisplayIDs() : Array(savedBrightness.keys)

            for displayID in displayIDs {
                var current: Float = 0
                guard getFn(displayID, &current) == 0 else { continue }

                let prev = lastObservedBrightness[displayID] ?? 0.0
                lastObservedBrightness[displayID] = current

                if current > 0.02 {
                    // User manually pressed F2 (or adjusted brightness): start/reset the countdown
                    if manualBrightenedAt[displayID] == nil || abs(current - prev) > 0.02 {
                        manualBrightenedAt[displayID] = now
                        if savedBrightness[displayID] == nil {
                            savedBrightness[displayID] = current
                        }
                    } else if let since = manualBrightenedAt[displayID],
                              now.timeIntervalSince(since) >= Double(autoRedimDelaySeconds) {
                        // Countdown elapsed with no further brightness adjustments -> smoothly re-dim back to 0
                        if setFn(displayID, 0.0) == 0 {
                            lastObservedBrightness[displayID] = 0.0
                            manualBrightenedAt.removeValue(forKey: displayID)
                        }
                    }
                } else {
                    manualBrightenedAt.removeValue(forKey: displayID)
                }
            }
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
