import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreGraphics
import AppKit

public final class ScreenCaptureEngine: NSObject, @unchecked Sendable {
    public var onVideoFrame: ((CVPixelBuffer, CMTime) -> Void)?
    public var onAudioPCM: ((Data, UInt32, UInt8) -> Void)?
    public var onCaptureError: ((String) -> Void)?

    private let videoQueue = DispatchQueue(label: "com.touchmac.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "com.touchmac.capture.audio", qos: .userInteractive)
    private let stateLock = NSLock()

    private var stream: SCStream?
    private var activeSource: CaptureSourceInfo?
    private var activeWindowID: CGWindowID?
    private var audioEnabled: Bool = true

    // Audio chunking buffer (Int16 interleaved, 48kHz stereo -> ~30ms per packet = 5760 bytes)
    private var pcmAccumulator = Data()
    private let targetPCMChunkBytes = 48_000 * 2 * 2 / 33 // ~30ms

    public static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestScreenRecordingPermission() {
        CGRequestScreenCaptureAccess()
    }

    public func currentSource() -> CaptureSourceInfo? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeSource
    }

    /// Queries the live on-screen Quartz bounds for the currently active capture source.
    /// This keeps window-relative touch coordinates accurate even if the user moves or resizes the game window.
    public func currentSourceFrame() -> CGRect? {
        stateLock.lock()
        let source = activeSource
        let windowID = activeWindowID
        stateLock.unlock()

        if let windowID,
           let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
           let first = list.first,
           let boundsDict = first[kCGWindowBounds as String] as? NSDictionary,
           let rect = CGRect(dictionaryRepresentation: boundsDict),
           rect.width > 10, rect.height > 10 {
            return rect
        }
        return source?.frame
    }

    public func listSources() async throws -> [CaptureSourceInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var results: [CaptureSourceInfo] = []

        for (index, display) in content.displays.enumerated() {
            let title = content.displays.count == 1 ? "主显示器 (整屏)" : "显示器 \(index + 1) (整屏)"
            results.append(CaptureSourceInfo(
                id: "display:\(display.displayID)",
                kind: "display",
                title: title,
                appName: "macOS 桌面",
                width: Int(display.frame.width),
                height: Int(display.frame.height),
                x: Double(display.frame.origin.x),
                y: Double(display.frame.origin.y),
                pid: nil
            ))
        }

        let selfPID = ProcessInfo.processInfo.processIdentifier
        let candidateWindows = content.windows.filter { window in
            guard window.isOnScreen else { return false }
            guard window.windowLayer == 0 else { return false }
            guard window.frame.width >= 240, window.frame.height >= 180 else { return false }
            guard let app = window.owningApplication, app.processID != selfPID else { return false }
            if app.bundleIdentifier == "com.apple.WindowManager" || app.bundleIdentifier == "com.apple.dock" {
                return false
            }
            return true
        }

        for window in candidateWindows {
            let appName = window.owningApplication?.applicationName ?? "应用窗口"
            let rawTitle = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = rawTitle.isEmpty ? appName : "\(appName) — \(rawTitle)"
            results.append(CaptureSourceInfo(
                id: "window:\(window.windowID)",
                kind: "window",
                title: title,
                appName: appName,
                width: Int(window.frame.width),
                height: Int(window.frame.height),
                x: Double(window.frame.origin.x),
                y: Double(window.frame.origin.y),
                pid: window.owningApplication?.processID
            ))
        }

        return results
    }

    public func startCapture(config: StreamConfig) async throws -> CaptureSourceInfo {
        await stopCapture()

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let filter: SCContentFilter
        let chosenSource: CaptureSourceInfo
        var chosenWindowID: CGWindowID? = nil

        if let requestedId = config.sourceId, requestedId.hasPrefix("window:"),
           let wid = UInt32(requestedId.dropFirst("window:".count)),
           let window = content.windows.first(where: { $0.windowID == wid }) {
            filter = SCContentFilter(desktopIndependentWindow: window)
            chosenWindowID = window.windowID
            let appName = window.owningApplication?.applicationName ?? "应用窗口"
            let rawTitle = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            chosenSource = CaptureSourceInfo(
                id: "window:\(window.windowID)",
                kind: "window",
                title: rawTitle.isEmpty ? appName : "\(appName) — \(rawTitle)",
                appName: appName,
                width: Int(window.frame.width),
                height: Int(window.frame.height),
                x: Double(window.frame.origin.x),
                y: Double(window.frame.origin.y),
                pid: window.owningApplication?.processID
            )
            // Bring the chosen game/app window to front so injected mouse clicks land cleanly on it.
            if let pid = window.owningApplication?.processID {
                DispatchQueue.main.async {
                    NSRunningApplication(processIdentifier: pid)?.activate(options: [])
                }
            }
        } else {
            let display: SCDisplay
            if let requestedId = config.sourceId, requestedId.hasPrefix("display:"),
               let did = UInt32(requestedId.dropFirst("display:".count)),
               let matched = content.displays.first(where: { $0.displayID == did }) {
                display = matched
            } else if let firstDisplay = content.displays.first {
                display = firstDisplay
            } else {
                throw NSError(domain: "TouchMac", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "未找到可捕获的显示器，请检查「屏幕录制」权限。"
                ])
            }
            let selfPID = ProcessInfo.processInfo.processIdentifier
            let selfWindows = content.windows.filter { $0.owningApplication?.processID == selfPID }
            filter = SCContentFilter(display: display, excludingWindows: selfWindows)
            chosenSource = CaptureSourceInfo(
                id: "display:\(display.displayID)",
                kind: "display",
                title: "显示器 (整屏)",
                appName: "macOS 桌面",
                width: Int(display.frame.width),
                height: Int(display.frame.height),
                x: Double(display.frame.origin.x),
                y: Double(display.frame.origin.y),
                pid: nil
            )
        }

        let streamConfig = makeStreamConfiguration(source: chosenSource, config: config)

        let newStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
        if config.audioEnabled {
            try newStream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
        }

        stateLock.withLock {
            self.stream = newStream
            self.activeSource = chosenSource
            self.activeWindowID = chosenWindowID
            self.audioEnabled = config.audioEnabled
            self.pcmAccumulator.removeAll(keepingCapacity: true)
        }

        try await newStream.startCapture()
        return chosenSource
    }

    public func stopCapture() async {
        let currentStream: SCStream? = stateLock.withLock {
            let s = stream
            stream = nil
            return s
        }

        if let currentStream {
            try? await currentStream.stopCapture()
        }
    }

    private func makeStreamConfiguration(source: CaptureSourceInfo, config: StreamConfig) -> SCStreamConfiguration {
        let sc = SCStreamConfiguration()
        // Compute scaled even output dimensions capped by config.maxWidth.
        // Force native Retina capture resolution (.best) so small UI/card text stays razor-sharp.
        let srcW = max(1, source.width)
        let srcH = max(1, source.height)
        let backingScale = max(2, Int((NSScreen.main?.backingScaleFactor ?? 2.0).rounded()))
        let nativePixelW = srcW * backingScale
        let desiredW = min(nativePixelW, config.maxWidth)
        let scale = Double(desiredW) / Double(srcW)
        let outW = max(2, Int((Double(srcW) * scale).rounded()) & ~1)
        let outH = max(2, Int((Double(srcH) * scale).rounded()) & ~1)

        sc.width = outW
        sc.height = outH
        sc.captureResolution = .best
        sc.scalesToFit = true
        sc.pixelFormat = kCVPixelFormatType_32BGRA
        sc.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, min(60, config.fps))))
        sc.queueDepth = 3
        sc.showsCursor = true
        sc.capturesAudio = config.audioEnabled
        sc.excludesCurrentProcessAudio = true
        sc.sampleRate = 48_000
        sc.channelCount = 2
        return sc
    }
}

extension ScreenCaptureEngine: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onCaptureError?("屏幕捕获中断：\(error.localizedDescription)")
    }
}

extension ScreenCaptureEngine: SCStreamOutput {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid else { return }

        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let statusRaw = attachments.first?[.status] as? Int,
                  let status = SCFrameStatus(rawValue: statusRaw),
                  status == .complete else {
                return
            }
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            onVideoFrame?(pixelBuffer, pts)

        case .audio:
            handleAudioSampleBuffer(sampleBuffer)

        default:
            break
        }
    }

    private func handleAudioSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }
        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return }

        let numSamples = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numSamples > 0 else { return }

        var blockBuffer: CMBlockBuffer?
        let maxBuffers = max(1, Int(asbd.mChannelsPerFrame))
        let listSize = MemoryLayout<AudioBufferList>.size + max(0, maxBuffers - 1) * MemoryLayout<AudioBuffer>.size
        let rawListPtr = UnsafeMutableRawPointer.allocate(byteCount: listSize, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { rawListPtr.deallocate() }
        let audioBufferListPtr = rawListPtr.assumingMemoryBound(to: AudioBufferList.self)

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr,
            bufferListSize: listSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferListPtr)
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let channels = max(1, min(2, Int(asbd.mChannelsPerFrame)))

        var interleaved = [Int16](repeating: 0, count: numSamples * channels)

        if isFloat {
            if isNonInterleaved {
                for ch in 0..<channels {
                    guard ch < buffers.count, let mData = buffers[ch].mData else { continue }
                    let floatPtr = mData.assumingMemoryBound(to: Float.self)
                    let count = min(numSamples, Int(buffers[ch].mDataByteSize) / MemoryLayout<Float>.size)
                    for i in 0..<count {
                        let clamped = max(-1.0, min(1.0, floatPtr[i]))
                        interleaved[i * channels + ch] = Int16(clamped * 32767.0)
                    }
                }
            } else if let mData = buffers.first?.mData {
                let floatPtr = mData.assumingMemoryBound(to: Float.self)
                let total = min(numSamples * channels, Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size)
                for i in 0..<total {
                    let clamped = max(-1.0, min(1.0, floatPtr[i]))
                    interleaved[i] = Int16(clamped * 32767.0)
                }
            }
        } else if let mData = buffers.first?.mData {
            let int16Ptr = mData.assumingMemoryBound(to: Int16.self)
            let total = min(numSamples * channels, Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size)
            for i in 0..<total {
                interleaved[i] = int16Ptr[i]
            }
        }

        interleaved.withUnsafeBytes { bytes in
            pcmAccumulator.append(contentsOf: bytes)
        }

        let sampleRate = UInt32(asbd.mSampleRate > 0 ? asbd.mSampleRate : 48_000)
        if pcmAccumulator.count >= targetPCMChunkBytes {
            let chunk = pcmAccumulator
            pcmAccumulator.removeAll(keepingCapacity: true)
            onAudioPCM?(chunk, sampleRate, UInt8(channels))
        }
    }
}
