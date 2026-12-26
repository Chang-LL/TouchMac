import Foundation
import CoreAudio

/// Controls the Mac's default output device mute state via CoreAudio.
/// Because ScreenCaptureKit taps audio pre-hardware attenuation, muting the Mac's physical speakers
/// keeps the Mac silent while the iPad continues receiving full-volume game/system audio.
public final class SystemAudioController: @unchecked Sendable {
    private let lock = NSLock()
    private var didMuteByUs = false
    private var previousMuteState: UInt32 = 0

    public init() {}

    public func muteMacIfNeeded() {
        lock.withLock {
            guard !didMuteByUs else { return }
            guard let deviceID = defaultOutputDeviceID() else { return }
            guard let currentMute = getMuteState(deviceID: deviceID) else { return }
            previousMuteState = currentMute
            if currentMute == 0 {
                if setMuteState(deviceID: deviceID, muted: true) {
                    didMuteByUs = true
                }
            }
        }
    }

    public func restoreMacMuteStateIfNeeded() {
        lock.withLock {
            guard didMuteByUs else { return }
            didMuteByUs = false
            guard let deviceID = defaultOutputDeviceID() else { return }
            _ = setMuteState(deviceID: deviceID, muted: previousMuteState != 0)
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func getMuteState(deviceID: AudioDeviceID) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return nil }
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted)
        guard status == noErr else { return nil }
        return muted
    }

    private func setMuteState(deviceID: AudioDeviceID, muted: Bool) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var isSettable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(deviceID, &address, &isSettable) == noErr, isSettable.boolValue else {
            return false
        }
        var value: UInt32 = muted ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
    }
}
