import Foundation
import IOKit.pwr_mgt
import TouchMacVirtualDisplay

/// Route 1 automatic keep-awake & plugged-in clamshell controller (zero sudo, crash-safe):
/// - Holds a native `IOPMAssertion` (PreventUserIdleSystemSleep) while any authorized iPad is connected.
/// - Optionally attaches a temporary `CGVirtualDisplay` while connected so plugged-in Macs can keep rendering
///   with the lid closed (Clamshell mode), and tears it down automatically when the last iPad disconnects
///   so macOS immediately resumes normal lid-closed sleep.
public final class SleepPreventionController: @unchecked Sendable {
    private let lock = NSLock()
    private var sleepAssertionID: IOPMAssertionID = 0
    private var hasSleepAssertion = false
    private let virtualDisplay = TMVirtualDisplayBridge()

    public init() {}

    deinit {
        deactivateAll()
    }

    public var isKeepingAwake: Bool {
        lock.withLock { hasSleepAssertion }
    }

    public var isVirtualDisplayActive: Bool {
        lock.withLock { virtualDisplay.isActive }
    }

    /// Updates active power/clamshell state based on whether clients are connected and user settings.
    public func update(hasAuthorizedClients: Bool, allowClamshell: Bool) {
        lock.withLock {
            guard hasAuthorizedClients else {
                releaseAssertionLocked()
                virtualDisplay.deactivate()
                return
            }

            acquireAssertionLocked()

            if allowClamshell {
                _ = virtualDisplay.activate(withWidth: 1920, height: 1200)
            } else if virtualDisplay.isActive {
                virtualDisplay.deactivate()
            }
        }
    }

    public func deactivateAll() {
        lock.withLock {
            releaseAssertionLocked()
            virtualDisplay.deactivate()
        }
    }

    private func acquireAssertionLocked() {
        guard !hasSleepAssertion else { return }
        var id: IOPMAssertionID = 0
        let reason = "TouchMac active remote session" as CFString
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &id
        )
        if status == kIOReturnSuccess {
            sleepAssertionID = id
            hasSleepAssertion = true
        }
    }

    private func releaseAssertionLocked() {
        guard hasSleepAssertion else { return }
        IOPMAssertionRelease(sleepAssertionID)
        sleepAssertionID = 0
        hasSleepAssertion = false
    }
}
