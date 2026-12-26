import Foundation
import CoreVideo
import CoreImage
import CoreMedia
import VideoToolbox
import ImageIO

public final class DualVideoEncoder: @unchecked Sendable {
    public var onJPEGFrame: ((Data, UInt16, UInt16, UInt32) -> Void)?
    public var onPNGFrame: ((Data, UInt16, UInt16, UInt32) -> Void)?
    public var onH264Init: ((Data, String, UInt16, UInt16) -> Void)?
    public var onH264Fragment: ((Data, Bool, UInt32) -> Void)?

    private let encodeQueue = DispatchQueue(label: "com.touchmac.video.encode", qos: .userInteractive)
    private let ciContext = CIContext(options: [
        .useSoftwareRenderer: false,
        .cacheIntermediates: false
    ])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private var mode: VideoMode = .jpeg
    private var quality: Int = 92
    private var targetFPS: Int = 30
    private var losslessStill: Bool = true
    private var jpegSeq: UInt32 = 0
    private var lastPixelBuffer: CVPixelBuffer?
    private var stillRefinementWorkItem: DispatchWorkItem?

    // H.264 state
    private var vtSession: VTCompressionSession?
    private var encodedWidth: Int32 = 0
    private var encodedHeight: Int32 = 0
    private let muxer = FMP4Muxer()
    private var cachedInitSegment: Data?
    private var cachedCodecString: String?
    private var cachedInitWidth: UInt16 = 0
    private var cachedInitHeight: UInt16 = 0
    private var pendingForceKeyframe = false
    private var lastPTS: CMTime = .invalid

    public init() {}

    deinit {
        invalidateVTSession()
    }

    public func updateConfig(mode: VideoMode, quality: Int, fps: Int, losslessStill: Bool = true) {
        encodeQueue.async { [weak self] in
            guard let self else { return }
            let modeChanged = self.mode != mode
            let qualityChanged = self.quality != quality
            let fpsChanged = self.targetFPS != fps
            self.mode = mode
            self.quality = quality
            self.targetFPS = max(15, min(60, fps))
            self.losslessStill = losslessStill

            if !losslessStill || mode != .jpeg {
                self.stillRefinementWorkItem?.cancel()
                self.stillRefinementWorkItem = nil
                self.lastPixelBuffer = nil
            }

            if mode == .jpeg {
                if modeChanged {
                    self.invalidateVTSession()
                }
            } else if modeChanged || qualityChanged || fpsChanged {
                self.invalidateVTSession()
                self.pendingForceKeyframe = true
            }
        }
    }

    public func requestKeyframe() {
        encodeQueue.async { [weak self] in
            self?.pendingForceKeyframe = true
        }
    }

    /// Returns cached fMP4 init segment for newly connected H.264 clients.
    public func currentH264Init() -> (data: Data, codec: String, width: UInt16, height: UInt16)? {
        encodeQueue.sync {
            guard let data = cachedInitSegment, let codec = cachedCodecString else { return nil }
            return (data, codec, cachedInitWidth, cachedInitHeight)
        }
    }

    public func encode(pixelBuffer: CVPixelBuffer, presentationTimeStamp: CMTime) {
        let retainedBuffer = pixelBuffer
        encodeQueue.async { [weak self] in
            guard let self else { return }
            switch self.mode {
            case .jpeg:
                self.encodeJPEG(retainedBuffer)
            case .h264:
                self.encodeH264(retainedBuffer, pts: presentationTimeStamp)
            }
        }
    }

    // MARK: - Sharp JPEG Mode

    private func encodeJPEG(_ pixelBuffer: CVPixelBuffer) {
        let width = UInt16(clamping: CVPixelBufferGetWidth(pixelBuffer))
        let height = UInt16(clamping: CVPixelBufferGetHeight(pixelBuffer))
        guard width > 0, height > 0 else { return }

        stillRefinementWorkItem?.cancel()
        stillRefinementWorkItem = nil

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let q = Float(max(45, min(98, quality))) / 100.0
        let options: [CIImageRepresentationOption: Any] = [
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): q
        ]
        guard let data = ciContext.jpegRepresentation(of: ciImage, colorSpace: colorSpace, options: options) else {
            return
        }
        jpegSeq &+= 1
        onJPEGFrame?(data, width, height, jpegSeq)

        // RDP-style progressive lossless refinement: when screen stops moving for 220ms,
        // emit one pixel-perfect lossless PNG frame so small card/UI text is razor-sharp.
        if losslessStill {
            lastPixelBuffer = pixelBuffer
            let expectedSeq = jpegSeq
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.mode == .jpeg, self.losslessStill, self.jpegSeq == expectedSeq,
                      let buf = self.lastPixelBuffer else { return }
                self.lastPixelBuffer = nil
                let w = UInt16(clamping: CVPixelBufferGetWidth(buf))
                let h = UInt16(clamping: CVPixelBufferGetHeight(buf))
                guard w > 0, h > 0 else { return }
                let stillImage = CIImage(cvPixelBuffer: buf)
                if let pngData = self.ciContext.pngRepresentation(of: stillImage, format: .RGBA8, colorSpace: self.colorSpace, options: [:]) {
                    self.jpegSeq &+= 1
                    self.onPNGFrame?(pngData, w, h, self.jpegSeq)
                }
            }
            stillRefinementWorkItem = work
            encodeQueue.asyncAfter(deadline: .now() + 0.22, execute: work)
        } else {
            lastPixelBuffer = nil
        }
    }

    // MARK: - Hardware H.264 fMP4 Mode

    private func encodeH264(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        let rawW = Int32(CVPixelBufferGetWidth(pixelBuffer))
        let rawH = Int32(CVPixelBufferGetHeight(pixelBuffer))
        // Ensure even dimensions for H.264
        let width = rawW & ~1
        let height = rawH & ~1
        guard width > 0, height > 0 else { return }

        if vtSession == nil || encodedWidth != width || encodedHeight != height {
            setupVTSession(width: width, height: height)
        }
        guard let session = vtSession else { return }

        var frameProperties: CFDictionary?
        if pendingForceKeyframe {
            frameProperties = [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary
            pendingForceKeyframe = false
        }

        let duration = CMTime(value: 1, timescale: CMTimeScale(max(1, targetFPS)))
        VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts,
            duration: duration,
            frameProperties: frameProperties,
            infoFlagsOut: nil
        ) { [weak self] status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let self else { return }
            self.handleEncodedH264Sample(sampleBuffer, width: UInt16(width), height: UInt16(height))
        }
    }

    private func setupVTSession(width: Int32, height: Int32) {
        invalidateVTSession()
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: width,
            height: height,
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session else { return }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_High_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: targetFPS))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: targetFPS * 2))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))

        // Bitrate scaled by quality (LAN generous bitrate for razor-sharp Retina UI/card text)
        let qualityFactor = Double(max(45, min(98, quality))) / 100.0
        let bitrate = Int(Double(width * height) * 11.0 * qualityFactor) // ~20-40 Mbps for Retina
        let clampedBitrate = max(8_000_000, min(42_000_000, bitrate))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: clampedBitrate))

        VTCompressionSessionPrepareToEncodeFrames(session)

        self.vtSession = session
        self.encodedWidth = width
        self.encodedHeight = height
        self.muxer.resetTimeline()
        self.cachedInitSegment = nil
        self.cachedCodecString = nil
        self.lastPTS = .invalid
        self.pendingForceKeyframe = true
    }

    private func invalidateVTSession() {
        if let session = vtSession {
            VTCompressionSessionInvalidate(session)
            vtSession = nil
        }
        encodedWidth = 0
        encodedHeight = 0
    }

    private func handleEncodedH264Sample(_ sampleBuffer: CMSampleBuffer, width: UInt16, height: UInt16) {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return
        }
        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        let isKeyframe = !notSync

        if isKeyframe, let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer) {
            if let (sps, pps) = extractParameterSets(from: formatDesc) {
                let codec = FMP4Muxer.codecString(fromSPS: sps)
                if cachedInitSegment == nil || cachedCodecString != codec || cachedInitWidth != width || cachedInitHeight != height {
                    let initSeg = muxer.makeInitSegment(width: width, height: height, sps: sps, pps: pps)
                    cachedInitSegment = initSeg
                    cachedCodecString = codec
                    cachedInitWidth = width
                    cachedInitHeight = height
                    onH264Init?(initSeg, codec, width, height)
                }
            }
        }

        guard cachedInitSegment != nil else { return }
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }

        var totalLength: Int = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let status = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard status == kCMBlockBufferNoErr, let ptr = dataPointer, totalLength > 0 else { return }
        let sampleData = Data(bytes: ptr, count: totalLength)

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let defaultDuration = 1.0 / Double(max(1, targetFPS))
        var frameDuration = defaultDuration
        if lastPTS.isValid && pts.isValid {
            let delta = CMTimeGetSeconds(CMTimeSubtract(pts, lastPTS))
            if delta > 0.005 && delta < 0.5 {
                frameDuration = delta
            }
        }
        lastPTS = pts

        let (fragment, seq) = muxer.makeMediaSegment(
            avccSampleData: sampleData,
            durationSeconds: frameDuration,
            isKeyframe: isKeyframe
        )
        onH264Fragment?(fragment, isKeyframe, seq)
    }

    private func extractParameterSets(from formatDesc: CMFormatDescription) -> (Data, Data)? {
        var spsPtr: UnsafePointer<UInt8>?
        var spsLen: Int = 0
        var ppsPtr: UnsafePointer<UInt8>?
        var ppsLen: Int = 0
        var count: Int = 0

        let s1 = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 0,
            parameterSetPointerOut: &spsPtr,
            parameterSetSizeOut: &spsLen,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: nil
        )
        let s2 = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDesc,
            parameterSetIndex: 1,
            parameterSetPointerOut: &ppsPtr,
            parameterSetSizeOut: &ppsLen,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: nil
        )
        guard s1 == noErr, s2 == noErr, let spsPtr, let ppsPtr, spsLen > 0, ppsLen > 0 else {
            return nil
        }
        return (Data(bytes: spsPtr, count: spsLen), Data(bytes: ppsPtr, count: ppsLen))
    }
}
